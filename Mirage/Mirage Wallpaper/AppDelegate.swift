//
//  Mirage Wallpaper
//
//  Copyright © 2026 王孝慈. All rights reserved.
//

import Cocoa
import SwiftUI

class AppDelegate: NSObject, NSApplicationDelegate {

    var statusItem: NSStatusItem!

    var mainWindowController: MainWindowController!
    private var _settingsWindowController: SettingsWindowController?
    var settingsWindowController: SettingsWindowController {
        if let existing = _settingsWindowController {
            return existing
        }
        let controller = SettingsWindowController(viewModel: globalSettingsViewModel)
        _settingsWindowController = controller
        return controller
    }

    var contentViewModel = ContentViewModel()
    lazy var wallpaperViewModel = WallpaperViewModel()
    var globalSettingsViewModel = GlobalSettingsViewModel()
    var workshopViewModel = WorkshopViewModel()
    var navigationModel = MainNavigationModel()
    lazy var mobileDevicesViewModel = MobileDevicesViewModel()
    lazy var peerSyncService = MirageSyncService()

    var importOpenPanel: NSOpenPanel!
    private var developerLogWindowController: DeveloperLogWindowController?
    private var developerLogWindowWasOpened = false
    private var isPreparingToTerminate = false
    private var localizationObserver: NSObjectProtocol?
    private var openWindowObserver: NSObjectProtocol?
    private var dynamicLockScreenSessionObservers: [NSObjectProtocol] = []
    private var dynamicLockScreenPowerObservers: [NSObjectProtocol] = []

    static var shared = AppDelegate()

    private static let isLoginItemLaunch = ProcessInfo.processInfo.arguments.contains("--launch-at-login")

    func applicationWillFinishLaunching(_ notification: Notification) {
        LegacyWorkshopMigration.runIfNeeded()
        if Self.isLoginItemLaunch {
            enterMenuBarMode()
        }
        setMainMenu()
        setStatusMenu()
        navigationModel.selection = globalSettingsViewModel.settings.startupSection
        self.mainWindowController = MainWindowController()
        applyDeveloperMode(enabled: globalSettingsViewModel.settings.isDeveloperModeEnabled)
        localizationObserver = NotificationCenter.default.addObserver(
            forName: MirageLocalization.didChangeNotification,
            object: MirageLocalization.shared,
            queue: .main
        ) { [weak self] _ in
            self?.refreshLocalizedChrome()
        }

        openWindowObserver = DistributedNotificationCenter.default().addObserver(
            forName: mirageOpenWindowNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.openMainWindow()
        }

        let lockCenter = DistributedNotificationCenter.default()
        dynamicLockScreenSessionObservers = [
            lockCenter.addObserver(forName: NSNotification.Name("com.apple.screenIsLocked"), object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    self.wallpaperViewModel.cancelExternalLockScreenHandoff()
                    let modeA = DynamicLockScreenManager.shared.isEnabled
                        && DynamicLockScreenManager.shared.isConfigured
                    let modeB = ScreenSaverDynamicLockScreenManager.shared.isEnabled
                        && ScreenSaverDynamicLockScreenManager.shared.isConfigured
                    guard modeA || modeB else { return }
                    if modeA, let container = try? MirageLockBridge.containerURL() {
                        MirageLockBridge.endDesktopHandoff(in: container)
                    }
                    guard await self.wallpaperViewModel.prepareForExternalLockScreen() else { return }
                    if modeB {
                        ScreenSaverDynamicLockScreenManager.shared.enterLockedState { [weak self] entered in
                            if !entered {
                                self?.wallpaperViewModel.resumeAfterExternalLockScreen()
                            }
                        }
                    }
                    if modeA { self.postDynamicLockScreenState(locked: true) }
                }
            },
            lockCenter.addObserver(forName: NSNotification.Name("com.apple.screenIsUnlocked"), object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    let modeA = DynamicLockScreenManager.shared.isEnabled
                        && DynamicLockScreenManager.shared.isConfigured
                    let modeB = ScreenSaverDynamicLockScreenManager.shared.isEnabled
                        && ScreenSaverDynamicLockScreenManager.shared.isConfigured
                    let saverWasLocked = ScreenSaverDynamicLockScreenManager.shared.isLocked
                        || ScreenSaverDynamicLockScreenManager.ownsDesktopSlots
                    guard modeA || modeB || saverWasLocked else {
                        self.wallpaperViewModel.resumeAfterExternalLockScreen()
                        return
                    }
                    if modeA {
                        if let container = try? MirageLockBridge.containerURL() {
                            MirageLockBridge.endDesktopHandoff(in: container)
                        }
                        self.postDynamicLockScreenState(locked: false)
                        MirageLockBridge.post(MirageLockBridge.desktopReadyNotification)
                    }
                    if saverWasLocked {
                        ScreenSaverDynamicLockScreenManager.shared.leaveLockedState()
                    }
                    self.wallpaperViewModel.resumeAfterExternalLockScreen()
                }
            }
        ]
        let workspace = NSWorkspace.shared.notificationCenter
        dynamicLockScreenPowerObservers = [
            workspace.addObserver(forName: NSWorkspace.screensDidSleepNotification, object: nil, queue: .main) { [weak self] _ in
                self?.postDynamicLockScreenSleep()
            },
            workspace.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
                self?.postDynamicLockScreenWake()
            },
            workspace.addObserver(forName: NSWorkspace.screensDidWakeNotification, object: nil, queue: .main) { [weak self] _ in
                self?.postDynamicLockScreenWake()
            }
        ]

        wallpaperViewModel.renderer.onProcessExit = { [weak self] screen, abnormal in
            guard abnormal, screen == 0 else { return }
            NSLog("[Mirage] 渲染子进程异常退出（屏幕 \(screen)）")
            _ = self
        }

        // The renderer keeps a black window up when it cannot decode, so this
        // alert is the only thing that tells the user why.
        wallpaperViewModel.renderer.onVideoError = { [weak self] screen, wallpaper, message in
            VideoTranscodeProgressModel.shared.finish(screen: screen)
            self?.contentViewModel.screenSaverFeedback = ScreenSaverFeedback(
                title: L("视频无法播放"),
                message: L("“%@”无法播放：%@", wallpaper.project.title, message)
            )
        }

        wallpaperViewModel.renderer.onVideoTranscodeProgress = { screen, wallpaper, progress, done in
            let model = VideoTranscodeProgressModel.shared
            if done {
                model.finish(screen: screen)
                NSLog("[Mirage] 视频转码结束: \(wallpaper.project.title)")
            } else {
                model.update(screen: screen,
                             title: wallpaper.project.title,
                             progress: progress)
            }
        }
    }

    private func postDynamicLockScreenState(locked: Bool) {
        let name = locked ? MirageLockBridge.lockedNotification : MirageLockBridge.unlockedNotification
        CFNotificationCenterPostNotification(
            CFNotificationCenterGetDarwinNotifyCenter(),
            CFNotificationName(name as CFString),
            nil,
            nil,
            true
        )
    }

    private func postDynamicLockScreenWake() {
        CFNotificationCenterPostNotification(
            CFNotificationCenterGetDarwinNotifyCenter(),
            CFNotificationName(MirageLockBridge.wakeNotification as CFString),
            nil,
            nil,
            true
        )
    }

    private func postDynamicLockScreenSleep() {
        CFNotificationCenterPostNotification(
            CFNotificationCenterGetDarwinNotifyCenter(),
            CFNotificationName(MirageLockBridge.sleepNotification as CFString),
            nil,
            nil,
            true
        )
    }

    private func currentScreenIsLocked() -> Bool {
        guard let session = CGSessionCopyCurrentDictionary() as? [String: Any] else { return false }
        for key in ["CGSSessionScreenIsLocked", "kCGSSessionScreenIsLocked"] {
            if let value = session[key] as? NSNumber { return value.boolValue }
            if let value = session[key] as? Bool { return value }
        }
        return false
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        guard urls.contains(where: { $0.scheme == "mirage" && $0.host == "editor" }) else { return }
        openMainWindow()
        EditorManager.shared.open()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        let launchedLocked = currentScreenIsLocked()
        if !launchedLocked {
            UserDefaults.standard.set(false, forKey: "Mirage.DynamicLockScreen.Locked")
            UserDefaults.standard.synchronize()
        }
        // Before any wallpaper is applied and before the screen-saver check can
        // restart WallpaperAgent: undoes an override the previous run died
        // holding, and clears the pre-2026-08 staticWP_ placeholder cache.
        DesktopOverrideService.shared.recoverAtLaunch()
        WorkshopImageLoader.shared.startCacheMaintenance()
        DispatchQueue.global(qos: .utility).async {
            Self.cleanupLegacyStorageIfNeeded()
        }

        DispatchQueue.main.async {
            self.contentViewModel.refresh()
        }

        SteamServiceManager.shared.start()
        mobileDevicesViewModel.startBackgroundReconnect()
        peerSyncService.start()

        DynamicLockScreenManager.shared.prepareAtLaunch()
        if ScreenSaverDynamicLockScreenManager.shared.isEnabled {
            ScreenSaverDynamicLockScreenManager.shared.setEnabled(true)
        }

        wallpaperViewModel.onCommittedWallpaperChanged = { key in
            MainActor.assumeIsolated {
                WallpaperFollowService.shared.assignmentDidCommit(on: key)
            }
        }
        WallpaperFollowService.shared.start(settings: globalSettingsViewModel.savedSettings)

        let dynamicLockScreenActive = (DynamicLockScreenManager.shared.isEnabled
            && DynamicLockScreenManager.shared.isConfigured)
            || (ScreenSaverDynamicLockScreenManager.shared.isEnabled
                && ScreenSaverDynamicLockScreenManager.shared.isConfigured)
        if launchedLocked && dynamicLockScreenActive {
            wallpaperViewModel.suspendForExternalLockScreen()
        } else if wallpaperViewModel.hasAnyWallpaper {
            wallpaperViewModel.restoreAllDisplays()
        }

        if !Self.isLoginItemLaunch {
            openMainWindow()
        } else {
            enterMenuBarMode()
        }

        UpdateManager.shared.start()

        PlaylistManager.shared.startRotators(wallpaperViewModel: wallpaperViewModel)
    }

    private static func cleanupLegacyStorageIfNeeded() {
        let fm = FileManager.default
        guard let appSupport = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first,
              let caches = fm.urls(for: .cachesDirectory, in: .userDomainMask).first else { return }
        let mirageSupport = appSupport.appendingPathComponent("Mirage", isDirectory: true)
        let legacyNowPlaying = mirageSupport.appendingPathComponent("NowPlaying", isDirectory: true)
        if fm.fileExists(atPath: legacyNowPlaying.path) {
            try? fm.removeItem(at: legacyNowPlaying)
        }
        let legacyVideoCache = mirageSupport.appendingPathComponent("VideoCache", isDirectory: true)
        if fm.fileExists(atPath: legacyVideoCache.path) {
            let newVideoCache = caches.appendingPathComponent("Mirage/VideoCache", isDirectory: true)
            if !fm.fileExists(atPath: newVideoCache.path) {
                try? fm.createDirectory(at: newVideoCache.deletingLastPathComponent(), withIntermediateDirectories: true)
                try? fm.moveItem(at: legacyVideoCache, to: newVideoCache)
            } else {
                try? fm.removeItem(at: legacyVideoCache)
            }
        }
        let legacySteamCmd = mirageSupport.appendingPathComponent("steamcmd", isDirectory: true)
        if let items = try? fm.contentsOfDirectory(at: legacySteamCmd, includingPropertiesForKeys: nil) {
            for item in items where item.lastPathComponent != "steamapps" {
                try? fm.removeItem(at: item)
            }
        }
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        mainWindowController?.synchronizeVisibility(refreshDisplay: true)
        scheduleSceneBackendRecommendation()
        DispatchQueue.main.async { [weak self] in
            self?.globalSettingsViewModel.refreshLoginItemStatus(persist: true)
        }
    }

    func applicationDidHide(_ notification: Notification) {
        mainWindowController?.synchronizeVisibility()
    }

    func applicationDidUnhide(_ notification: Notification) {
        mainWindowController?.synchronizeVisibility(refreshDisplay: true)
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !self.mainWindowController.window.isVisible || self.mainWindowController.window.isMiniaturized {
            openMainWindow()
        }
        return true
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard !isPreparingToTerminate else { return .terminateLater }
        isPreparingToTerminate = true
        WallpaperFollowService.shared.stop()
        PlaylistManager.shared.stopAllRotators()
        ScreenSaverManager.shared.flushConfigurationUpdates()
        DynamicLockScreenManager.shared.flushConfigurationUpdates()
        ScreenSaverDynamicLockScreenManager.shared.applicationWillTerminate()
        DesktopOverrideService.shared.finalizeForApplicationTermination()
        DesktopOverrideService.shared.prepareForApplicationTermination {
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }

    func applicationWillTerminate(_ notification: Notification) {
        WallpaperFollowService.shared.stop()
        WallpaperBakeService.shared.cancelAll()
        PlaylistManager.shared.stopAllRotators()
        if developerLogWindowWasOpened {
            MirageLogService.shared.saveAutomatically()
        }
        wallpaperViewModel.saveRuntime()
        wallpaperViewModel.flushPendingSaves()
        ScreenSaverManager.shared.flushConfigurationUpdates()
        DynamicLockScreenManager.shared.flushConfigurationUpdates()
        if !isPreparingToTerminate {
            ScreenSaverDynamicLockScreenManager.shared.applicationWillTerminate()
            DesktopOverrideService.shared.finalizeForApplicationTermination()
            DesktopOverrideService.shared.prepareForApplicationTermination {}
        }
        // This method returns directly into process exit, so the renderers must
        // be reaped here and now. Anything deferred would never run and a hung
        // renderer would outlive the app as an orphan still drawing on the
        // desktop. Bounded to roughly two seconds in total.
        wallpaperViewModel.renderer.stopAllAndWait()

        SteamServiceManager.shared.shutdown()
        mobileDevicesViewModel.stopPairing()
        peerSyncService.stop()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        return false
    }

    func scheduleSceneBackendRecommendation() {
        DispatchQueue.main.async { [weak self] in
            guard let self, !self.isPreparingToTerminate, NSApp.isActive,
                  let window = self.mainWindowController?.window, window.isKeyWindow,
                  window.isVisible, !window.isMiniaturized, window.attachedSheet == nil,
                  NSApp.modalWindow == nil else { return }
            let model = self.globalSettingsViewModel
            let recommendation = SceneBackendRecommendation()
            guard !model.isFirstLaunch, !model.isSettingsPresented,
                  recommendation.shouldPresent(selection: model.savedSettings.sceneBackend) else { return }
            let alert = NSAlert()
            alert.messageText = L("切换到 Metal 渲染场景壁纸？")
            alert.informativeText = L("默认使用 Vulkan。Metal 是 macOS 的原生渲染后端，可提升部分场景的性能。选择继续使用 Vulkan 后将不再提示，随时可在“设置”中的“性能”页面切换。")
            alert.addButton(withTitle: L("切换到 Metal"))
            alert.addButton(withTitle: L("继续使用 Vulkan")).keyEquivalent = "\u{1b}"
            alert.beginSheetModal(for: window) { response in
                switch response {
                case .alertFirstButtonReturn:
                    model.settings.sceneBackend = .metal
                    model.save()
                case .alertSecondButtonReturn:
                    recommendation.decline()
                default: break
                }
            }
            recommendation.didPresent()
        }
    }

    @objc func openSettingsWindow() {
        NSApp.setActivationPolicy(.regular)
        openMainWindow()
        guard let parent = mainWindowController.window,
              let settingsWindow = settingsWindowController.window else { return }
        if parent.attachedSheet === settingsWindow { return }
        guard parent.attachedSheet == nil else { return }
        globalSettingsViewModel.isSettingsPresented = true
        parent.beginSheet(settingsWindow)
    }

    func closeSettingsWindow(commit: Bool) {
        if commit {
            globalSettingsViewModel.save(confirmSceneBackend: true)
        } else {
            globalSettingsViewModel.reset()
        }
        globalSettingsViewModel.isSettingsPresented = false
        guard let settingsWindow = _settingsWindowController?.window else { return }
        if let parent = settingsWindow.sheetParent {
            parent.endSheet(settingsWindow)
        } else {
            settingsWindow.orderOut(nil)
        }
    }

    @objc func openSteamAPIKeySettings() {
        globalSettingsViewModel.selection = 1
        openSettingsWindow()
    }

    @objc func openMainWindow() {
        mainWindowController.prepareForPresentation()
        NSApp.setActivationPolicy(.regular)
        NSApp.unhide(nil)
        if !self.mainWindowController.window.isVisible,
           UserDefaults.standard.string(forKey: "NSWindow Frame MainWindow") == nil {
            self.mainWindowController.window.center()
        }
        if mainWindowController.window.isMiniaturized {
            mainWindowController.window.deminiaturize(nil)
        }
        self.mainWindowController.window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        mainWindowController.synchronizeVisibility(refreshDisplay: true)
    }

    func restoreMainWindowFocus() {
        guard let window = mainWindowController?.window, window.isVisible else { return }
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }

    func hideDockIconIfNoWindowsAreVisible() {
        DispatchQueue.main.async {
            guard !NSApp.windows.contains(where: { $0.isVisible }) else { return }
            self.enterMenuBarMode()
        }
    }

    func enterMenuBarMode() {
        NSApp.setActivationPolicy(.accessory)
    }

    func applyStatusItemVisibility(hidden: Bool) {
        statusItem?.isVisible = !hidden
    }

    func applyDeveloperMode(enabled: Bool) {
        if enabled {
            MirageLogService.shared.start()
            developerLogWindowWasOpened = true
            if developerLogWindowController == nil {
                developerLogWindowController = DeveloperLogWindowController()
            }
            developerLogWindowController?.showWindow(nil)
        } else if developerLogWindowController?.window?.isVisible == true {
            developerLogWindowController?.close()
        }
    }

    @MainActor @objc func toggleFilter() {
        self.contentViewModel.isFilterReveal.toggle()
    }

    @objc func openSteamSetup() {
        contentViewModel.isSteamSetupPresented = true
    }

    private func refreshLocalizedChrome() {
        setMainMenu()
        setStatusMenu()
        mainWindowController?.refreshLocalizedTitle()
        _settingsWindowController?.window?.title = L("设置")
        developerLogWindowController?.refreshLocalization()
    }
}
