//
//  Mirage Wallpaper
//
//  Copyright © 2026 王孝慈. All rights reserved.
//

import Cocoa
import CryptoKit
import ImageIO

/// Replaces the macOS desktop picture with a still frame of the live wallpaper,
/// so the menu bar, Dock and every other surface that samples the desktop for
/// its tint agrees with what is actually on screen.
///
/// Two user-visible behaviours, mirroring Wallpaper Engine's "override
/// wallpaper" option:
///
/// - ON  (`persistent`): the override survives quitting Mirage and is re-taken
///   whenever the wallpaper changes. The user's own picture is never restored
///   until they turn the option off.
/// - OFF (`transient`): the override exists only while Mirage runs, purely for
///   tint consistency, and the user's picture is restored on quit.
///
/// The mode is persisted *before* the desktop picture is touched, so a run that
/// dies without restoring (crash, SIGKILL, power loss) is detectable at the next
/// launch: a `transient` marker that outlived its process means the restore
/// never happened, and `recoverAtLaunch()` performs it.
final class DesktopOverrideService {

    static let shared = DesktopOverrideService()

    private enum Mode: String {
        /// The desktop picture is the user's own; nothing to undo.
        case none
        /// Overriding only for this run. MUST be restored on quit.
        case transient
        /// Overriding across launches, at the user's request.
        case persistent
    }

    private enum Key {
        static let mode = "DesktopOverrideMode"
        static let backups = "DesktopOverrideBackups"
        static let displays = "DesktopOverrideDisplays"
        static let installed = "DesktopOverrideInstalled"
        static let pendingInstalled = "DesktopOverridePendingInstalled"
        static let verifiedBackups = "DesktopOverrideVerifiedBackups"
        static let ownedCacheHashes = "DesktopOverrideOwnedCacheHashes"
        static let cacheBookmark = "DesktopOverrideCacheBookmark"
        static let originalSnapshots = "DesktopOverrideOriginalSnapshots"
        static let preservedAcrossPowerOff = "DesktopOverridePreservedAcrossPowerOff"
        static let unbackedPersistentKeys = "DesktopOverrideUnbackedPersistentKeys"
    }

    private struct CaptureGeometry: Codable, Equatable {
        let frame: CGRect
        let backingScaleFactor: CGFloat
        let topInset: CGFloat
    }

    private struct OriginalSnapshot: Codable {
        let url: URL
        let wallpaperID: String?
        let geometry: CaptureGeometry
    }

    private struct CaptureRequest: Equatable {
        let id: UUID
        let wallpaperID: String?
        let geometry: CaptureGeometry
        let space: String?
    }

    private struct RestoreTarget {
        let key: String
        let space: String?
        let backup: DesktopWallpaperBackup
    }

    /// Not `.cachesDirectory`: the system may purge caches at any time, and a
    /// desktop picture whose file has vanished makes WallpaperAgent silently
    /// reset the slot to `default` — losing the user's wallpaper irrecoverably.
    private let directory: URL
    private let defaults = UserDefaults.standard
    private let ioQueue = DispatchQueue(label: "cn.laobamac.Mirage.desktopOverride")
    private var pendingCapture: [CGDirectDisplayID: DispatchWorkItem] = [:]
    private var captureRequests: [CGDirectDisplayID: CaptureRequest] = [:]
    private var deferredCaptures: [CGDirectDisplayID: WEWallpaper] = [:]
    private var notchRefreshDisplays: Set<CGDirectDisplayID> = []
    private var captureGeometries: [CGDirectDisplayID: CaptureGeometry] = [:]
    private var screenParametersObserver: NSObjectProtocol?
    private var activeSpaceObserver: NSObjectProtocol?
    private var powerOffObserver: NSObjectProtocol?
    private static let captureRetryDelays: [TimeInterval] = [1.0, 2.0, 4.0, 6.0, 8.0, 10.0]
    private var pendingTargets: Set<URL> = [] {
        didSet {
            fileLifecycleLock.lock()
            protectedCaptureTargets = pendingTargets.union(snapshotSourceLeases.keys)
            fileLifecycleLock.unlock()
        }
    }
    private var protectedCaptureTargets: Set<URL> = []
    private var snapshotSourceLeases: [URL: Int] = [:]
    private var unpublishedTargets: Set<URL> = []
    private var pendingPrune: DispatchWorkItem?
    private var cacheAccessPromptShown = false
    private let ownedCacheHashesLock = NSLock()
    private let fileLifecycleLock = NSRecursiveLock()
    private var isTerminating = false
    private var isSystemPoweringOff = false
    private var isRestoring = false
    private var restoreGeneration = UUID()
    private var recoveryDisplayKeys: Set<String> = []
    private var shouldPruneLegacy = true

    private init() {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appending(path: "Mirage/DesktopOverride")
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        self.directory = base
        screenParametersObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in self?.screenParametersDidChange() }
        activeSpaceObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in self?.resumeStaticOverride() }
        powerOffObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.willPowerOffNotification, object: nil, queue: .main
        ) { [weak self] _ in self?.isSystemPoweringOff = true }
    }

    deinit {
        if let screenParametersObserver {
            NotificationCenter.default.removeObserver(screenParametersObserver)
        }
        if let activeSpaceObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(activeSpaceObserver)
        }
        if let powerOffObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(powerOffObserver)
        }
    }

    private func isPowerOffTermination() -> Bool {
        if isSystemPoweringOff { return true }
        guard let event = NSAppleEventManager.shared().currentAppleEvent,
              let reason = event.attributeDescriptor(forKeyword: AEKeyword(kAEQuitReason))?.typeCodeValue else {
            return false
        }
        let powerOffReasons: [OSType] = [
            OSType(kAERestart),
            OSType(kAEShutDown),
            OSType(kAELogOut),
            OSType(kAEReallyLogOut)
        ]
        if powerOffReasons.contains(reason) {
            isSystemPoweringOff = true
            return true
        }
        return false
    }

    private var mode: Mode {
        get { Mode(rawValue: defaults.string(forKey: Key.mode) ?? "") ?? .none }
        set {
            if newValue == .none {
                defaults.removeObject(forKey: Key.mode)
            } else {
                defaults.set(newValue.rawValue, forKey: Key.mode)
            }
            // The marker is the only crash evidence there is, so it must reach
            // disk before the desktop picture changes rather than at the next
            // periodic flush.
            defaults.synchronize()
        }
    }

    private var isEnabled: Bool {
        AppDelegate.shared.globalSettingsViewModel.settings.shouldOverrideWallpaper
    }

    private var capturesSuspended: Bool {
        defaults.bool(forKey: "Mirage.DynamicLockScreen.Locked")
            || ScreenSaverDynamicLockScreenManager.ownsDesktopSlots
    }

    private var dynamicLockScreenConfiguration: DynamicLockScreenConfiguration? {
        guard let container = FileManager.default.containerURL(
                forSecurityApplicationGroupIdentifier: MirageLockBridge.groupID),
              let data = try? Data(contentsOf: container.appendingPathComponent(
                "dynamic-lock-screen.json")) else { return nil }
        return try? JSONDecoder().decode(DynamicLockScreenConfiguration.self, from: data)
    }

    private var preserveForDynamicLockScreen: Bool {
        guard defaults.bool(forKey: DynamicLockScreenManager.enabledKey),
              let configuration = dynamicLockScreenConfiguration else { return false }
        return configuration.enabled != false && !configuration.displays.isEmpty
    }

    private var disabledExtensionConfiguration: DynamicLockScreenConfiguration? {
        guard !defaults.bool(forKey: DynamicLockScreenManager.enabledKey),
              DynamicLockScreenModeStore.active != .extensionMode,
              let configuration = dynamicLockScreenConfiguration,
              configuration.enabled == false else { return nil }
        return configuration
    }

    // MARK: - Launch recovery

    /// Must run before anything that can restart WallpaperAgent (i.e. before the
    /// screen-saver install check), and before the first wallpaper is applied.
    func recoverAtLaunch() {
        registerExistingOverrideHashes()
        reconcileInstalledOverrides()
        let preservedAcrossPowerOff = defaults.bool(forKey: Key.preservedAcrossPowerOff)
        if preservedAcrossPowerOff {
            defaults.removeObject(forKey: Key.preservedAcrossPowerOff)
            defaults.synchronize()
        }
        if mode == .transient && !preserveForDynamicLockScreen && !preservedAcrossPowerOff {
            recoveryDisplayKeys = storedOverrideDisplayKeys()
        }
        if !capturesSuspended {
            repairDanglingDesktopPointer()
        }
        if !recoveryDisplayKeys.isEmpty && !capturesSuspended {
            restore(keys: recoveryDisplayKeys)
        } else {
            pruneAllExcept([])
            cleanSystemCacheIfEnabled()
        }
        didChangeNotchOptimization()
    }

    private func repairDanglingDesktopPointer() {
        guard !preserveForDynamicLockScreen, let store = DesktopWallpaperStore.read() else { return }
        for screen in NSScreen.screens {
            guard let displayID = displayID(for: screen),
                  let uuid = displayUUID(for: displayID),
                  let current = store.picture(for: uuid, in: activeSpace(for: displayID))?.url,
                  isMirageGenerated(current),
                  !FileManager.default.fileExists(atPath: current.path) else { continue }
            let key = backupKey(for: displayID)
            adoptLegacyOverride(for: displayID, key: key, current: current)
            if let backup = storedBackupRecords()[key], isUsablePicture(backup.url) {
                setDesktopImage(backup.url, for: screen, options: backup.options?.workspaceOptions ?? [:])
            } else if let installed = storedInstalledOverrides()[key], isUsablePicture(installed) {
                var pending = storedPendingOverrides()
                pending[key] = installed
                savePendingOverrides(pending)
                setDesktopImage(installed, for: screen)
            }
        }
    }

    // MARK: - Applying

    /// Requests a fresh still for `screenIndex` and installs it as that screen's
    /// desktop picture. Coalesced per screen.
    func scheduleCapture(for screenIndex: Int, wallpaper: WEWallpaper) {
        guard let displayID = AppDelegate.shared.wallpaperViewModel.renderer
            .displayID(for: screenIndex) else { return }
        scheduleCapture(forDisplay: displayID, wallpaper: wallpaper)
    }

    func scheduleCapture(forDisplay displayID: CGDirectDisplayID, wallpaper: WEWallpaper) {
        if isTerminating || isRestoring || capturesSuspended { return }
        guard wallpaper.isValid, wallpaper.kind != .unsupported,
              let screen = screen(for: displayID) else { return }
        let geometry = captureGeometry(for: screen)
        captureGeometries[displayID] = geometry
        pendingCapture[displayID]?.cancel()
        let request = CaptureRequest(id: UUID(), wallpaperID: wallpaper.id, geometry: geometry,
                                     space: activeSpace(for: displayID))
        captureRequests[displayID] = request
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.captureRequests[displayID] == request else { return }
            self.pendingCapture[displayID] = nil
            self.capture(forDisplay: displayID, wallpaper: wallpaper, request: request)
        }
        pendingCapture[displayID] = work
        DispatchQueue.main.async(execute: work)
    }

    /// Re-takes the still for every screen that currently has a wallpaper.
    func scheduleCaptureForAllScreens() {
        if isTerminating || isRestoring || capturesSuspended { return }
        let viewModel = AppDelegate.shared.wallpaperViewModel
        for displayID in viewModel.renderer.activeDisplayIDs {
            guard let wallpaper = viewModel.renderer.currentWallpaper(onDisplay: displayID) else { continue }
            scheduleCapture(forDisplay: displayID, wallpaper: wallpaper)
        }
    }

    func resumeStaticOverride() {
        guard !isTerminating, !isRestoring, !capturesSuspended, !preserveForDynamicLockScreen else { return }
        let activeKeys = Set(NSScreen.screens.compactMap { displayID(for: $0) }.map { backupKey(for: $0) })
        let recoverable = recoveryDisplayKeys.intersection(activeKeys)
        if !recoverable.isEmpty {
            restore(keys: recoverable)
        } else {
            scheduleCaptureForAllScreens()
        }
    }

    @MainActor
    func finalizeForApplicationTermination() {
        guard preserveForDynamicLockScreen else { return }
        guard isEnabled || isPowerOffTermination() else {
            DynamicLockScreenManager.shared.restoreSystemDesktopFallbacks()
            DynamicLockScreenManager.shared.refreshExtension()
            return
        }
        scheduleCaptureForAllScreens()
        let deadline = Date().addingTimeInterval(1.5)
        while Date() < deadline && (!pendingCapture.isEmpty || !captureRequests.isEmpty) {
            RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.05))
        }
        DynamicLockScreenManager.shared.refreshExtension()
    }

    private func screen(for displayID: CGDirectDisplayID) -> NSScreen? {
        NSScreen.screens.first {
            ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?
                .uint32Value == displayID
        }
    }

    private func captureGeometry(for screen: NSScreen) -> CaptureGeometry {
        let enabled = AppDelegate.shared.globalSettingsViewModel.settings.shouldOptimizeNotch
        return CaptureGeometry(frame: screen.frame, backingScaleFactor: screen.backingScaleFactor,
                               topInset: enabled ? screen.safeAreaInsets.top : 0)
    }

    private func screenParametersDidChange() {
        let connected = Set(NSScreen.screens.compactMap { displayID(for: $0) })
        for displayID in Array(captureGeometries.keys) where !connected.contains(displayID) {
            pendingCapture.removeValue(forKey: displayID)?.cancel()
            captureRequests[displayID] = nil
            deferredCaptures[displayID] = nil
            captureGeometries[displayID] = nil
            notchRefreshDisplays.remove(displayID)
        }
        for screen in NSScreen.screens {
            guard let displayID = displayID(for: screen),
                  let previous = captureGeometries[displayID],
                  previous != captureGeometry(for: screen) else { continue }
            refreshNotchWallpaper(forDisplay: displayID)
        }
    }

    private func isCurrentCapture(_ request: CaptureRequest, forDisplay displayID: CGDirectDisplayID) -> Bool {
        guard captureRequests[displayID] == request, !isTerminating, !isRestoring, !capturesSuspended,
              request.space == activeSpace(for: displayID),
              let screen = screen(for: displayID), captureGeometry(for: screen) == request.geometry else { return false }
        return AppDelegate.shared.wallpaperViewModel.renderer
            .currentWallpaper(onDisplay: displayID)?.id == request.wallpaperID
    }

    private func capture(forDisplay displayID: CGDirectDisplayID, wallpaper: WEWallpaper,
                         request: CaptureRequest, attempt: Int = 0, fallbackAttempt: Int = 0) {
        guard captureRequests[displayID] == request, !isTerminating, !isRestoring, !capturesSuspended else { return }
        guard AppDelegate.shared.wallpaperViewModel.renderer.currentWallpaper(onDisplay: displayID)?.id == wallpaper.id else {
            captureRequests[displayID] = nil
            return
        }
        guard let screen = screen(for: displayID) else {
            captureRequests[displayID] = nil
            return
        }
        guard request.space == activeSpace(for: displayID), request.geometry == captureGeometry(for: screen) else {
            scheduleCapture(forDisplay: displayID, wallpaper: wallpaper)
            return
        }
        if !preserveForDynamicLockScreen {
            if let pending = storedPendingOverrides()[backupKey(for: displayID)] {
                deferredCaptures[displayID] = wallpaper
                captureRequests[displayID] = nil
                verifyDesktopImage(pending, forDisplay: displayID)
                return
            }
            guard backUpUserPictureIfNeeded(on: screen, displayID: displayID, space: request.space) else {
                let delays: [TimeInterval] = [0.2, 0.5, 1.0, 2.0]
                if fallbackAttempt < delays.count, disabledExtensionConfiguration != nil,
                   let uuid = displayUUID(for: displayID),
                   DesktopWallpaperStore.read()?.usesMirageExtension(for: uuid, in: request.space) == true {
                    DispatchQueue.main.asyncAfter(deadline: .now() + delays[fallbackAttempt]) { [weak self] in
                        self?.capture(forDisplay: displayID, wallpaper: wallpaper, request: request,
                                      attempt: attempt, fallbackAttempt: fallbackAttempt + 1)
                    }
                } else {
                    captureRequests[displayID] = nil
                }
                return
            }
        }
        if notchRefreshDisplays.remove(displayID) != nil,
           let original = storedOriginalSnapshots()[backupKey(for: displayID)],
           original.wallpaperID == wallpaper.id,
           original.geometry.frame == request.geometry.frame,
           original.geometry.backingScaleFactor == request.geometry.backingScaleFactor,
           isUsablePicture(original.url) {
            processSnapshot(original, forDisplay: displayID, wallpaper: wallpaper,
                            request: request, ownsSource: false, attempt: attempt)
            return
        }
        let target = directory.appending(path: "override-\(UUID().uuidString).heic")
        pendingTargets.insert(target)
        unpublishedTargets.insert(target)
        AppDelegate.shared.wallpaperViewModel.renderer.snapshot(
            onDisplay: displayID, path: target.path
        ) { [weak self] ok in
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                guard self.captureRequests[displayID] == request else {
                    self.removeCaptureArtifacts(for: target)
                    self.pendingTargets.remove(target)
                    return
                }
                let current = AppDelegate.shared.wallpaperViewModel.renderer
                    .currentWallpaper(onDisplay: displayID)
                guard current?.id == request.wallpaperID else {
                    self.removeCaptureArtifacts(for: target)
                    self.pendingTargets.remove(target)
                    self.captureRequests[displayID] = nil
                    return
                }
                if ok, FileManager.default.fileExists(atPath: target.path) {
                    NSLog("[Mirage] 已捕获壁纸实时画面 (显示器=\(displayID))")
                    let original = OriginalSnapshot(url: target, wallpaperID: wallpaper.id,
                                                    geometry: request.geometry)
                    self.processSnapshot(original, forDisplay: displayID, wallpaper: wallpaper,
                                         request: request, ownsSource: true, attempt: attempt)
                    return
                }
                self.removeCaptureArtifacts(for: target)
                let delay = Self.captureRetryDelays[
                    min(attempt, Self.captureRetryDelays.count - 1)]
                self.pendingTargets.remove(target)
                NSLog("[Mirage] 壁纸实时画面暂不可用，稍后重试 (显示器=\(displayID))")
                DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                    guard let self, self.captureRequests[displayID] == request else { return }
                    self.capture(
                        forDisplay: displayID, wallpaper: wallpaper,
                        request: request, attempt: attempt + 1)
                }
            }
        }
    }

    private func processSnapshot(_ original: OriginalSnapshot, forDisplay displayID: CGDirectDisplayID,
                                 wallpaper: WEWallpaper?, request: CaptureRequest,
                                 ownsSource: Bool, attempt: Int = 0) {
        let source = original.url
        guard isCurrentCapture(request, forDisplay: displayID) else {
            if ownsSource {
                removeCaptureArtifacts(for: source)
                pendingTargets.remove(source)
            }
            if captureRequests[displayID] == request {
                captureRequests[displayID] = nil
                rescheduleCapture(forDisplay: displayID, wallpaper: wallpaper)
            }
            return
        }
        guard request.geometry.topInset > 0 else {
            finishSnapshot(original, output: source, forDisplay: displayID, wallpaper: wallpaper,
                           request: request, ownsSource: ownsSource, attempt: attempt)
            return
        }
        let target = directory.appending(path: "override-\(UUID().uuidString).png")
        pendingTargets.insert(target)
        unpublishedTargets.insert(target)
        retainSnapshotSource(source)
        ioQueue.async { [weak self] in
            let output = autoreleasepool {
                try? DesktopWallpaperNotchMask.write(
                    from: source, to: target, screenHeight: request.geometry.frame.height,
                    topInset: request.geometry.topInset)
            }
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                defer { self.releaseSnapshotSource(source) }
                self.finishSnapshot(original, output: output, forDisplay: displayID, wallpaper: wallpaper,
                                    request: request, ownsSource: ownsSource, attempt: attempt, target: target)
            }
        }
    }

    private func retainSnapshotSource(_ url: URL) {
        fileLifecycleLock.lock()
        defer { fileLifecycleLock.unlock() }
        snapshotSourceLeases[url, default: 0] += 1
        protectedCaptureTargets = pendingTargets.union(snapshotSourceLeases.keys)
    }

    private func releaseSnapshotSource(_ url: URL) {
        fileLifecycleLock.lock()
        defer { fileLifecycleLock.unlock() }
        if let count = snapshotSourceLeases[url], count > 1 {
            snapshotSourceLeases[url] = count - 1
        } else {
            snapshotSourceLeases[url] = nil
        }
        protectedCaptureTargets = pendingTargets.union(snapshotSourceLeases.keys)
    }

    private func finishSnapshot(_ original: OriginalSnapshot, output: URL?, forDisplay displayID: CGDirectDisplayID,
                                wallpaper: WEWallpaper?, request: CaptureRequest, ownsSource: Bool,
                                attempt: Int, target: URL? = nil) {
        guard isCurrentCapture(request, forDisplay: displayID), let output else {
            if let target {
                removeCaptureArtifacts(for: target)
                pendingTargets.remove(target)
            }
            if ownsSource {
                removeCaptureArtifacts(for: original.url)
                pendingTargets.remove(original.url)
            }
            guard captureRequests[displayID] == request else { return }
            if !isCurrentCapture(request, forDisplay: displayID) {
                captureRequests[displayID] = nil
                rescheduleCapture(forDisplay: displayID, wallpaper: wallpaper)
                return
            }
            guard let wallpaper else {
                captureRequests[displayID] = nil
                return
            }
            let delay = Self.captureRetryDelays[min(attempt, Self.captureRetryDelays.count - 1)]
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                guard let self, self.captureRequests[displayID] == request else { return }
                self.capture(forDisplay: displayID, wallpaper: wallpaper, request: request, attempt: attempt + 1)
            }
            return
        }
        let source = ownsSource ? canonicalizeSnapshot(at: original.url) : original.url
        var originals = storedOriginalSnapshots()
        originals[backupKey(for: displayID)] = OriginalSnapshot(
            url: source, wallpaperID: original.wallpaperID, geometry: request.geometry)
        saveOriginalSnapshots(originals)
        pendingTargets.remove(source)
        let canonical = output == original.url ? source : canonicalizeSnapshot(at: output)
        if preserveForDynamicLockScreen {
            installDynamicLockScreenFallback(canonical, forDisplay: displayID, request: request)
            return
        }
        if installedURL(for: displayID)?.resolvingSymlinksInPath() == canonical.resolvingSymlinksInPath(),
           let uuid = displayUUID(for: displayID),
           DesktopWallpaperStore.read()?.matches(canonical, for: uuid, in: request.space) == true {
            pendingTargets.remove(canonical)
            captureRequests[displayID] = nil
            schedulePrune()
            cleanSystemCacheIfEnabled()
            return
        }
        install(canonical, forDisplay: displayID, request: request)
    }

    private func rescheduleCapture(forDisplay displayID: CGDirectDisplayID, wallpaper: WEWallpaper?) {
        if let wallpaper {
            guard AppDelegate.shared.wallpaperViewModel.renderer.currentWallpaper(onDisplay: displayID)?.id == wallpaper.id
            else { return }
            scheduleCapture(forDisplay: displayID, wallpaper: wallpaper)
        } else {
            refreshNotchWallpaper(forDisplay: displayID)
        }
    }

    private func installDynamicLockScreenFallback(
        _ url: URL,
        forDisplay displayID: CGDirectDisplayID,
        request: CaptureRequest
    ) {
        Task { @MainActor [weak self] in
            guard let self, self.isCurrentCapture(request, forDisplay: displayID) else {
                self?.removeCaptureArtifacts(for: url)
                self?.pendingTargets.remove(url)
                if self?.captureRequests[displayID] == request { self?.captureRequests[displayID] = nil }
                return
            }
            if !self.preserveForDynamicLockScreen {
                self.install(url, forDisplay: displayID, request: request)
                return
            }
            do {
                _ = try DynamicLockScreenManager.shared.updateDesktopFallback(
                    from: url, forDisplay: displayID)
            } catch {
                NSLog("[Mirage] 更新动态锁屏桌面备用图失败: \(error.localizedDescription)")
            }
            self.pendingTargets.remove(url)
            self.captureRequests[displayID] = nil
            self.removeCaptureArtifacts(for: url)
        }
    }

    private func install(_ url: URL, forDisplay displayID: CGDirectDisplayID,
                         request: CaptureRequest) {
        fileLifecycleLock.lock()
        defer { fileLifecycleLock.unlock() }
        guard isCurrentCapture(request, forDisplay: displayID) else {
            pendingTargets.remove(url)
            removeCaptureArtifacts(for: url)
            if captureRequests[displayID] == request { captureRequests[displayID] = nil }
            return
        }
        if preserveForDynamicLockScreen {
            installDynamicLockScreenFallback(url, forDisplay: displayID, request: request)
            return
        }
        guard let screen = screen(for: displayID),
              storedPendingOverrides()[backupKey(for: displayID, space: request.space)] == nil,
              backUpUserPictureIfNeeded(on: screen, displayID: displayID, space: request.space),
              request.space == activeSpace(for: displayID) else {
            pendingTargets.remove(url)
            removeCaptureArtifacts(for: url)
            captureRequests[displayID] = nil
            return
        }
        mode = isEnabled ? .persistent : .transient
        let key = backupKey(for: displayID, space: request.space)
        var displayKeys = storedOverrideDisplayKeys()
        displayKeys.insert(key)
        saveOverrideDisplayKeys(displayKeys)
        var pending = storedPendingOverrides()
        pending[key] = url
        savePendingOverrides(pending)
        setDesktopImage(url, for: screen)
        pendingTargets.remove(url)
        captureRequests[displayID] = nil
        verifyDesktopImage(url, forDisplay: displayID, space: request.space, key: key)
    }

    private func displayID(for screen: NSScreen) -> CGDirectDisplayID? {
        (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value
    }

    private func displayUUID(for displayID: CGDirectDisplayID) -> String? {
        guard let uuid = CGDisplayCreateUUIDFromDisplayID(displayID)?.takeRetainedValue() else { return nil }
        return CFUUIDCreateString(nil, uuid) as String
    }

    private func activeSpace(for displayID: CGDirectDisplayID) -> String? {
        displayUUID(for: displayID).flatMap(DesktopWallpaperStore.activeSpace)
    }

    private func isUsablePicture(_ url: URL) -> Bool {
        guard url.isFileURL,
              let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isReadableKey]),
              values.isRegularFile == true, values.isReadable == true,
              let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return false }
        return CGImageSourceGetCount(source) > 0
    }

    @discardableResult
    private func backUpUserPictureIfNeeded(on screen: NSScreen,
                                           displayID: CGDirectDisplayID, space: String?) -> Bool {
        guard let uuid = displayUUID(for: displayID),
              let store = DesktopWallpaperStore.read() else {
            return failBackup(NSLocalizedString("无法读取系统壁纸配置，已暂停壁纸覆盖", comment: ""), forDisplay: displayID)
        }
        let key = backupKey(for: displayID, space: space)
        let picture = store.picture(for: uuid, in: space)
        let currentURL = NSWorkspace.shared.desktopImageURL(for: screen)?.resolvingSymlinksInPath()
        if let picture, isMirageGenerated(picture.url) {
            adoptLegacyOverride(for: displayID, key: key, current: picture.url)
            let hasBackup = storedBackupRecords()[key].map({ isUsablePicture($0.url) }) == true
            let isUnbackedPersistent = isEnabled && storedUnbackedPersistentKeys().contains(key)
            guard storedOverrideDisplayKeys().contains(key), hasBackup || isUnbackedPersistent else {
                return failBackup(NSLocalizedString("找不到可用的原壁纸备份，已暂停壁纸覆盖", comment: ""), forDisplay: displayID)
            }
            return true
        }
        let backup: DesktopWallpaperBackup
        if let picture, (currentURL == nil || currentURL == picture.url), isUsablePicture(picture.url) {
            guard let options = picture.options ?? (currentURL == picture.url
                ? NSWorkspace.shared.desktopImageOptions(for: screen).map(DesktopWallpaperOptions.init) : nil)
            else {
                return failBackup(NSLocalizedString("无法读取原壁纸的显示选项，已暂停壁纸覆盖", comment: ""), forDisplay: displayID)
            }
            backup = DesktopWallpaperBackup(url: picture.url, options: options,
                                            encodedOptions: picture.encodedOptions)
        } else if picture == nil, let currentURL, store.usesMirageExtension(for: uuid, in: space),
                  let fallback = disabledExtensionBackup(for: displayID, on: screen, currentURL: currentURL) {
            backup = fallback
        } else if picture == nil, isEnabled, store.hasDesktopSlot(for: uuid, in: space),
                  !store.usesMirageExtension(for: uuid, in: space) {
            if let currentURL, !isMirageGenerated(currentURL), isUsablePicture(currentURL) {
                let options = NSWorkspace.shared.desktopImageOptions(for: screen).map(DesktopWallpaperOptions.init)
                backup = DesktopWallpaperBackup(url: currentURL, options: options, encodedOptions: nil)
            } else {
                var unbacked = storedUnbackedPersistentKeys()
                unbacked.insert(key)
                saveUnbackedPersistentKeys(unbacked)
                return true
            }
        } else {
            return failBackup(picture == nil
                ? NSLocalizedString("系统壁纸格式不受支持或当前空间无法确定，已暂停壁纸覆盖", comment: "")
                : NSLocalizedString("系统壁纸读取结果不一致或图片不可用，已暂停壁纸覆盖", comment: ""), forDisplay: displayID)
        }
        var records = storedBackupRecords()
        records[key] = backup
        saveBackupRecords(records)
        return true
    }

    private func failBackup(_ reason: String, forDisplay displayID: CGDirectDisplayID) -> Bool {
        NSLog("[Mirage] %@ (%u)", reason, displayID)
        return false
    }

    private func disabledExtensionBackup(for displayID: CGDirectDisplayID, on screen: NSScreen,
                                         currentURL: URL) -> DesktopWallpaperBackup? {
        guard let configuration = disabledExtensionConfiguration,
              !isMirageGenerated(currentURL), isUsablePicture(currentURL) else { return nil }
        let displayKey = baseBackupKey(for: displayID)
        let record = configuration.displays.values.first { $0.displayKey == displayKey }
            ?? configuration.displays["display-\(displayID)"].flatMap { $0.displayKey == nil ? $0 : nil }
        guard let fallback = record?.systemFallbackPath,
              FileManager.default.contentsEqual(atPath: currentURL.path, andPath: fallback),
              let options = NSWorkspace.shared.desktopImageOptions(for: screen) else { return nil }
        return DesktopWallpaperBackup(url: currentURL, options: DesktopWallpaperOptions(options), encodedOptions: nil)
    }

    private func adoptLegacyOverride(for displayID: CGDirectDisplayID, key: String, current: URL) {
        guard isMirageGenerated(current) else { return }
        let legacyKey = baseBackupKey(for: displayID)
        let current = current.resolvingSymlinksInPath()
        let installed = storedInstalledOverrides()[legacyKey]?.resolvingSymlinksInPath()
        let pending = storedPendingOverrides()[legacyKey]?.resolvingSymlinksInPath()
        let matchesLegacy = installed == current || pending == current
        let canAdoptDisplayBackup = matchesLegacy
            || (installed == nil && pending == nil && isGeneratedOverride(current))
        var backups = storedBackupRecords()
        if backups[key] == nil {
            if key != legacyKey, canAdoptDisplayBackup,
               let backup = backups[legacyKey], isUsablePicture(backup.url) {
                backups[key] = backup
            } else {
                let legacy = storedLegacyBackups()
                let candidates = [legacy[key], key != legacyKey && canAdoptDisplayBackup ? legacy[legacyKey] : nil]
                guard isGeneratedOverride(current) || matchesLegacy,
                      let url = candidates.compactMap({ $0 }).first(where: {
                          !isMirageGenerated($0) && isUsablePicture($0)
                      }) else { return }
                backups[key] = DesktopWallpaperBackup(url: url.resolvingSymlinksInPath(),
                                                       options: nil, encodedOptions: nil)
            }
            saveBackupRecords(backups)
        }
        guard let backup = backups[key], isUsablePicture(backup.url) else { return }
        let wasRecovering = recoveryDisplayKeys.contains(legacyKey)
        var keys = storedOverrideDisplayKeys()
        keys.insert(key)
        if key != legacyKey, canAdoptDisplayBackup {
            var installed = storedInstalledOverrides()
            var pending = storedPendingOverrides()
            if installed[legacyKey]?.resolvingSymlinksInPath() == current {
                installed.removeValue(forKey: legacyKey)
                installed[key] = current
                saveInstalledOverrides(installed)
            }
            if pending[legacyKey]?.resolvingSymlinksInPath() == current {
                pending.removeValue(forKey: legacyKey)
                savePendingOverrides(pending)
            }
            if installed[legacyKey] == nil, pending[legacyKey] == nil {
                keys.remove(legacyKey)
                recoveryDisplayKeys.remove(legacyKey)
            }
        }
        saveOverrideDisplayKeys(keys)
        if wasRecovering { recoveryDisplayKeys.insert(key) }
    }

    func prepareForApplicationTermination(completion: @escaping () -> Void) {
        isTerminating = true
        cancelCaptures()
        if !preserveForDynamicLockScreen, !isEnabled, mode == .transient,
           isPowerOffTermination(),
           AppDelegate.shared.globalSettingsViewModel.savedSettings.autoStart {
            defaults.set(true, forKey: Key.preservedAcrossPowerOff)
            defaults.synchronize()
            DispatchQueue.main.async(execute: completion)
            return
        }
        restoreIfTransient(completion: completion)
    }

    func restoreIfTransient(completion: (() -> Void)? = nil) {
        guard !capturesSuspended, !preserveForDynamicLockScreen, !isEnabled, mode != .none else {
            if isEnabled && mode == .transient { mode = .persistent }
            if let completion { DispatchQueue.main.async(execute: completion) }
            return
        }
        restore(completion: completion)
    }

    private func cancelCaptures() {
        pendingCapture.values.forEach { $0.cancel() }
        pendingCapture.removeAll()
        pendingPrune?.cancel()
        pendingPrune = nil
        captureRequests.removeAll()
        deferredCaptures.removeAll()
        notchRefreshDisplays.removeAll()
    }

    private func restore(keys: Set<String>? = nil, completion: (() -> Void)? = nil) {
        cancelCaptures()
        isRestoring = true
        let generation = UUID()
        restoreGeneration = generation
        let initialStore = DesktopWallpaperStore.read()
        let records = storedBackupRecords()
        var targets: [CGDirectDisplayID: RestoreTarget] = [:]
        var outstanding = storedOverrideDisplayKeys()
        outstanding.formUnion(storedInstalledOverrides().keys)
        outstanding.formUnion(storedPendingOverrides().keys)
        saveOverrideDisplayKeys(outstanding)
        for screen in NSScreen.screens {
            guard let displayID = displayID(for: screen),
                  let uuid = displayUUID(for: displayID) else { continue }
            let space = activeSpace(for: displayID)
            let key = backupKey(for: displayID, space: space)
            guard outstanding.contains(key), keys?.contains(key) != false,
                  let current = initialStore?.picture(for: uuid, in: space) else { continue }
            let pending = storedPendingOverrides()[key]
            if !isMirageGenerated(current.url), pending == nil {
                finishRestoring(key: key)
                continue
            }
            guard let backup = records[key], isUsablePicture(backup.url) else {
                if storedUnbackedPersistentKeys().contains(key) {
                    finishRestoring(key: key)
                }
                continue
            }
            if !isMirageGenerated(current.url), current.url != backup.url.resolvingSymlinksInPath() {
                continue
            }
            guard space == activeSpace(for: displayID) else { continue }
            targets[displayID] = RestoreTarget(key: key, space: space, backup: backup)
            setDesktopImage(backup.url, for: screen, options: backup.options?.workspaceOptions ?? [:])
        }
        verifyRestoration(targets, generation: generation,
                          deadline: Date().addingTimeInterval(2), completion: completion)
    }

    private func verifyRestoration(_ targets: [CGDirectDisplayID: RestoreTarget], generation: UUID,
                                   deadline: Date, completion: (() -> Void)?) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in
            guard let self, self.restoreGeneration == generation else { return }
            var remaining = targets
            if let store = DesktopWallpaperStore.read() {
                for (displayID, target) in targets {
                    let backup = target.backup
                    guard let uuid = self.displayUUID(for: displayID),
                          target.space == self.activeSpace(for: displayID),
                          store.matches(backup.url, for: uuid, in: target.space) else { continue }
                    if let savedOptions = backup.options,
                       backup.encodedOptions == nil || !store.matches(backup, for: uuid, in: target.space) {
                        guard let screen = self.screen(for: displayID),
                              NSWorkspace.shared.desktopImageURL(for: screen)?.resolvingSymlinksInPath()
                                == backup.url.resolvingSymlinksInPath(),
                              let options = NSWorkspace.shared.desktopImageOptions(for: screen),
                              savedOptions.matches(options) else { continue }
                    }
                    self.finishRestoring(key: target.key)
                    remaining.removeValue(forKey: displayID)
                }
            }
            if !remaining.isEmpty && Date() < deadline {
                self.verifyRestoration(remaining, generation: generation,
                                       deadline: deadline, completion: completion)
                return
            }
            for displayID in remaining.keys {
                NSLog("[Mirage] %@ (%u)", NSLocalizedString("系统未确认原壁纸恢复结果", comment: ""), displayID)
            }
            self.isRestoring = false
            let outstanding = self.storedOverrideDisplayKeys()
            self.mode = outstanding.isEmpty ? .none
                : self.isEnabled && self.recoveryDisplayKeys.isEmpty ? .persistent : .transient
            self.pruneAllExcept([], synchronously: self.isTerminating)
            self.cleanSystemCacheIfEnabled(synchronously: self.isTerminating)
            if let completion { completion() }
            if !self.isTerminating { self.scheduleCaptureForAllScreens() }
        }
    }

    private func finishRestoring(key: String) {
        fileLifecycleLock.lock()
        defer { fileLifecycleLock.unlock() }
        var installed = storedInstalledOverrides()
        installed.removeValue(forKey: key)
        saveInstalledOverrides(installed)
        var pending = storedPendingOverrides()
        pending.removeValue(forKey: key)
        savePendingOverrides(pending)
        var outstanding = storedOverrideDisplayKeys()
        outstanding.remove(key)
        saveOverrideDisplayKeys(outstanding)
        recoveryDisplayKeys.remove(key)
        var originals = storedOriginalSnapshots()
        originals.removeValue(forKey: key)
        saveOriginalSnapshots(originals)
        var unbacked = storedUnbackedPersistentKeys()
        if unbacked.remove(key) != nil {
            saveUnbackedPersistentKeys(unbacked)
        }
    }

    private func storedUnbackedPersistentKeys() -> Set<String> {
        Set(defaults.stringArray(forKey: Key.unbackedPersistentKeys) ?? [])
    }

    private func saveUnbackedPersistentKeys(_ values: Set<String>) {
        if values.isEmpty {
            defaults.removeObject(forKey: Key.unbackedPersistentKeys)
        } else {
            defaults.set(values.sorted(), forKey: Key.unbackedPersistentKeys)
        }
        defaults.synchronize()
    }

    private func storedOriginalSnapshots() -> [String: OriginalSnapshot] {
        guard let data = defaults.data(forKey: Key.originalSnapshots),
              let originals = try? JSONDecoder().decode([String: OriginalSnapshot].self, from: data)
        else { return [:] }
        return originals.filter { isGeneratedOverride($0.value.url) }
    }

    private func saveOriginalSnapshots(_ originals: [String: OriginalSnapshot]) {
        fileLifecycleLock.lock()
        defer { fileLifecycleLock.unlock() }
        if originals.isEmpty {
            defaults.removeObject(forKey: Key.originalSnapshots)
        } else if let data = try? JSONEncoder().encode(originals) {
            defaults.set(data, forKey: Key.originalSnapshots)
        }
        defaults.synchronize()
    }

    private func storedBackupRecords() -> [String: DesktopWallpaperBackup] {
        guard let data = defaults.data(forKey: Key.verifiedBackups),
              let records = try? JSONDecoder().decode([String: DesktopWallpaperBackup].self, from: data)
        else { return [:] }
        return records.filter { !isMirageGenerated($0.value.url) }
    }

    private func saveBackupRecords(_ records: [String: DesktopWallpaperBackup]) {
        guard let data = try? JSONEncoder().encode(records) else { return }
        defaults.set(data, forKey: Key.verifiedBackups)
        let legacy = storedLegacyBackups()
        saveBackups(legacy.merging(records.mapValues(\.url)) { _, verified in verified })
    }

    private func storedLegacyBackups() -> [String: URL] {
        guard let data = defaults.data(forKey: Key.backups),
              let values = try? JSONDecoder().decode([String: URL].self, from: data) else { return [:] }
        return values
    }

    private func baseBackupKey(for displayID: CGDirectDisplayID) -> String {
        DisplayRegistry.shared.key(forDisplay: displayID)?.rawValue ?? "display:\(displayID)"
    }

    private func backupKey(for displayID: CGDirectDisplayID, space: String?) -> String {
        let base = baseBackupKey(for: displayID)
        if let space, !space.isEmpty { return "\(base)|space:\(space)" }
        return base
    }

    private func backupKey(for displayID: CGDirectDisplayID) -> String {
        backupKey(for: displayID, space: activeSpace(for: displayID))
    }

    private func storedBackups() -> [String: URL] {
        storedBackupRecords().mapValues(\.url).filter { isUsablePicture($0.value) }
    }

    private func saveBackups(_ values: [String: URL]) {
        if values.isEmpty {
            defaults.removeObject(forKey: Key.backups)
        } else if let data = try? JSONEncoder().encode(values) {
            defaults.set(data, forKey: Key.backups)
        }
        defaults.synchronize()
    }

    private func backupURL(for displayID: CGDirectDisplayID) -> URL? {
        storedBackups()[backupKey(for: displayID)]
    }

    private func storedInstalledOverrides() -> [String: URL] {
        guard let data = defaults.data(forKey: Key.installed),
              let values = try? JSONDecoder().decode([String: URL].self, from: data) else {
            return [:]
        }
        return values
    }

    private func saveInstalledOverrides(_ values: [String: URL]) {
        fileLifecycleLock.lock()
        defer { fileLifecycleLock.unlock() }
        if values.isEmpty {
            defaults.removeObject(forKey: Key.installed)
        } else if let data = try? JSONEncoder().encode(values) {
            defaults.set(data, forKey: Key.installed)
        }
        defaults.synchronize()
    }

    private func installedURL(for displayID: CGDirectDisplayID) -> URL? {
        storedInstalledOverrides()[backupKey(for: displayID)]
    }

    private func storedPendingOverrides() -> [String: URL] {
        guard let data = defaults.data(forKey: Key.pendingInstalled),
              let values = try? JSONDecoder().decode([String: URL].self, from: data) else { return [:] }
        return values
    }

    private func savePendingOverrides(_ values: [String: URL]) {
        fileLifecycleLock.lock()
        defer { fileLifecycleLock.unlock() }
        if values.isEmpty {
            defaults.removeObject(forKey: Key.pendingInstalled)
        } else if let data = try? JSONEncoder().encode(values) {
            defaults.set(data, forKey: Key.pendingInstalled)
        }
        defaults.synchronize()
    }

    private func reconcileInstalledOverrides() {
        guard let store = DesktopWallpaperStore.read() else { return }
        var currentValues: [String: URL] = [:]
        for screen in NSScreen.screens {
            guard let displayID = displayID(for: screen),
                  let uuid = displayUUID(for: displayID),
                  let current = store.picture(for: uuid, in: activeSpace(for: displayID))?.url,
                  isGeneratedOverride(current), isUsablePicture(current) else { continue }
            let key = backupKey(for: displayID)
            adoptLegacyOverride(for: displayID, key: key, current: current)
            currentValues[key] = current
        }
        let values = storedInstalledOverrides().merging(currentValues) { _, current in current }
        saveInstalledOverrides(values)
        var keys = storedOverrideDisplayKeys()
        keys.formUnion(values.keys)
        keys.formUnion(storedPendingOverrides().keys)
        saveOverrideDisplayKeys(keys)
    }

    func dynamicLockScreenFallbackURL(forDisplay displayID: CGDirectDisplayID) -> URL? {
        if let configuration = dynamicLockScreenConfiguration {
            let displayKey = baseBackupKey(for: displayID)
            let record = configuration.displays["display-\(displayID)"]
                ?? configuration.displays.values.first { $0.displayKey == displayKey }
            if let path = record?.desktopFallbackPath,
               path != record?.systemFallbackPath,
               FileManager.default.fileExists(atPath: path) {
                return URL(fileURLWithPath: path)
            }
        }
        if let installed = installedURL(for: displayID),
           FileManager.default.fileExists(atPath: installed.path) {
            return installed
        }
        if let original = storedOriginalSnapshots()[backupKey(for: displayID)]?.url,
           isUsablePicture(original) {
            return original
        }
        return nil
    }

    func dynamicLockScreenSystemFallbackURL(forDisplay displayID: CGDirectDisplayID) -> URL? {
        if let backup = backupURL(for: displayID) {
            return backup
        }
        if let screen = screen(for: displayID),
           let current = NSWorkspace.shared.desktopImageURL(for: screen),
           !isMirageGenerated(current) {
            var isDirectory: ObjCBool = false
            if FileManager.default.fileExists(atPath: current.path, isDirectory: &isDirectory),
               !isDirectory.boolValue {
                return current
            }
        }
        let fallback = Self.systemFallbackPicture()
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: fallback.path, isDirectory: &isDirectory),
              !isDirectory.boolValue else { return nil }
        return fallback
    }

    private func storedOverrideDisplayKeys() -> Set<String> {
        Set(defaults.stringArray(forKey: Key.displays) ?? [])
    }

    private func saveOverrideDisplayKeys(_ values: Set<String>) {
        if values.isEmpty {
            defaults.removeObject(forKey: Key.displays)
        } else {
            defaults.set(values.sorted(), forKey: Key.displays)
        }
        defaults.synchronize()
    }

    /// Picked by enumeration rather than a hardcoded name: the bundled set is
    /// renamed with every macOS release (and macOS 26 has no `Solid Colors/`).
    private static func systemFallbackPicture() -> URL {
        let directory = URL(filePath: "/System/Library/Desktop Pictures")
        let candidates = (try? FileManager.default.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: nil,
            options: .skipsHiddenFiles)) ?? []
        let heic = candidates
            .filter { $0.pathExtension.lowercased() == "heic" }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
        return heic.first ?? directory
    }

    // MARK: - Files

    private func isGeneratedOverride(_ url: URL) -> Bool {
        url.resolvingSymlinksInPath().path
            .hasPrefix(directory.resolvingSymlinksInPath().path + "/")
    }

    /// A still written by the pre-2026-08 placeholder implementation.
    private func isLegacyPlaceholder(_ url: URL) -> Bool {
        url.lastPathComponent.hasPrefix("staticWP_")
    }

    private func isDynamicLockScreenFallback(_ url: URL) -> Bool {
        guard let container = FileManager.default.containerURL(
            forSecurityApplicationGroupIdentifier: MirageLockBridge.groupID)
        else { return false }
        let directory = container.appendingPathComponent(
            "DynamicLockScreen/DesktopFallbacks", isDirectory: true)
        return url.resolvingSymlinksInPath().path
            .hasPrefix(directory.resolvingSymlinksInPath().path + "/")
    }

    /// Any file Mirage generated, past or present. Used everywhere a value must
    /// not be mistaken for the user's own picture — above all the backup key,
    /// which is what a restore ultimately points the desktop back at.
    private func isMirageGenerated(_ url: URL) -> Bool {
        isGeneratedOverride(url) || isLegacyPlaceholder(url)
            || isDynamicLockScreenFallback(url)
    }

    private func canonicalizeSnapshot(at url: URL) -> URL {
        fileLifecycleLock.lock()
        defer { fileLifecycleLock.unlock() }
        guard let data = try? Data(contentsOf: url, options: .mappedIfSafe) else { return url }
        let digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        let canonical = directory.appending(path: "override-\(digest).\(url.pathExtension)")
        pendingTargets.remove(url)
        if canonical != url {
            if FileManager.default.fileExists(atPath: canonical.path) {
                removeCaptureArtifacts(for: url)
            } else {
                do {
                    try FileManager.default.moveItem(at: url, to: canonical)
                    unpublishedTargets.remove(url)
                    removeCaptureCompanions(for: url)
                } catch {
                    pendingTargets.insert(url)
                    return url
                }
            }
        }
        pendingTargets.insert(canonical)
        return canonical
    }

    private func removeCaptureCompanions(for url: URL) {
        try? FileManager.default.removeItem(at: url.appendingPathExtension("json"))
        guard let entries = try? FileManager.default.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: nil) else { return }
        let prefix = ".\(url.lastPathComponent)-"
        for entry in entries where entry.lastPathComponent.hasPrefix(prefix) {
            try? FileManager.default.removeItem(at: entry)
        }
    }

    private func removeCaptureArtifacts(for url: URL) {
        fileLifecycleLock.lock()
        defer { fileLifecycleLock.unlock() }
        if unpublishedTargets.remove(url) == nil {
            guard let protected = protectedOverrideURLs(includeCaptures: false),
                  !protected.contains(url.resolvingSymlinksInPath()) else { return }
        }
        try? FileManager.default.removeItem(at: url)
        removeCaptureCompanions(for: url)
    }

    private func schedulePrune() {
        pendingPrune?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.pendingPrune = nil
            self.pruneAllExcept([])
        }
        pendingPrune = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 2, execute: work)
    }

    private func protectedOverrideURLs(includeCaptures: Bool = true) -> Set<URL>? {
        guard let references = DesktopWallpaperStore.read()?.referencedURLs else { return nil }
        var protected = references
        protected.formUnion(storedInstalledOverrides().values.map { $0.resolvingSymlinksInPath() })
        protected.formUnion(storedPendingOverrides().values.map { $0.resolvingSymlinksInPath() })
        protected.formUnion(storedOriginalSnapshots().values.map { $0.url.resolvingSymlinksInPath() })
        protected.formUnion(NSScreen.screens.compactMap {
            NSWorkspace.shared.desktopImageURL(for: $0)?.resolvingSymlinksInPath()
        })
        if includeCaptures {
            protected.formUnion(pendingTargets.map { $0.resolvingSymlinksInPath() })
            protected.formUnion(snapshotSourceLeases.keys.map { $0.resolvingSymlinksInPath() })
        }
        return protected
    }

    private func pruneAllExcept(_ keep: Set<URL>, synchronously: Bool = false) {
        let workspaceURLs = NSScreen.screens.compactMap {
            NSWorkspace.shared.desktopImageURL(for: $0)?.resolvingSymlinksInPath()
        }
        let operation = { [weak self] in
            guard let self else { return }
            self.fileLifecycleLock.lock()
            defer { self.fileLifecycleLock.unlock() }
            guard let references = DesktopWallpaperStore.read()?.referencedURLs else { return }
            let allProtected = references.union(keep).union(workspaceURLs)
                .union(self.storedInstalledOverrides().values.map { $0.resolvingSymlinksInPath() })
                .union(self.storedPendingOverrides().values.map { $0.resolvingSymlinksInPath() })
                .union(self.storedOriginalSnapshots().values.map { $0.url.resolvingSymlinksInPath() })
                .union(self.protectedCaptureTargets.map { $0.resolvingSymlinksInPath() })
            guard let urls = try? FileManager.default.contentsOfDirectory(
                at: self.directory, includingPropertiesForKeys: nil) else { return }
            for url in urls {
                let name = url.lastPathComponent
                guard name.hasPrefix("override-") || name.hasPrefix(".override-") else { continue }
                guard !allProtected.contains(url.resolvingSymlinksInPath()),
                      !allProtected.contains(where: {
                          name == $0.lastPathComponent + ".json" || name.hasPrefix("." + $0.lastPathComponent + "-")
                      }) else { continue }
                try? FileManager.default.removeItem(at: url)
            }
            guard self.shouldPruneLegacy else { return }
            self.shouldPruneLegacy = false
            let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            if let legacy = try? FileManager.default.contentsOfDirectory(
                at: caches, includingPropertiesForKeys: nil, options: .skipsHiddenFiles) {
                for url in legacy where self.isLegacyPlaceholder(url)
                    && !allProtected.contains(url.resolvingSymlinksInPath()) {
                    try? FileManager.default.removeItem(at: url)
                }
            }
        }
        if synchronously { ioQueue.sync(execute: operation) }
        else { ioQueue.async(execute: operation) }
    }

    private var systemCacheDirectory: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appending(path: "Library/Containers/com.apple.wallpaper.agent/Data/Library/Caches/com.apple.wallpaper.caches/extension-com.apple.wallpaper.extension.image")
    }

    private var supportsSystemCacheCleaning: Bool {
        ProcessInfo.processInfo.operatingSystemVersion.majorVersion >= 26
    }

    private func cacheHash(for url: URL) -> String {
        SHA256.hash(data: Data(url.path.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    private func storedOwnedCacheHashes() -> Set<String> {
        ownedCacheHashesLock.lock()
        defer { ownedCacheHashesLock.unlock() }
        return Set(defaults.stringArray(forKey: Key.ownedCacheHashes) ?? [])
    }

    private func updateOwnedCacheHashes(_ update: (inout Set<String>) -> Void) {
        ownedCacheHashesLock.lock()
        defer { ownedCacheHashesLock.unlock() }
        var values = Set(defaults.stringArray(forKey: Key.ownedCacheHashes) ?? [])
        let previous = values
        update(&values)
        guard values != previous else { return }
        if values.isEmpty {
            defaults.removeObject(forKey: Key.ownedCacheHashes)
        } else {
            defaults.set(values.sorted(), forKey: Key.ownedCacheHashes)
        }
        defaults.synchronize()
    }

    private func registerOwnedCacheURL(_ url: URL) {
        guard isGeneratedOverride(url) else { return }
        let hash = cacheHash(for: url)
        updateOwnedCacheHashes { values in
            values.insert(hash)
        }
    }

    private func registerExistingOverrideHashes() {
        var discovered: Set<String> = []
        if let urls = try? FileManager.default.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: nil) {
            for url in urls where url.pathExtension.lowercased() == "heic" {
                discovered.insert(cacheHash(for: url))
            }
        }
        for url in storedInstalledOverrides().values where isGeneratedOverride(url) {
            discovered.insert(cacheHash(for: url))
        }
        updateOwnedCacheHashes { values in
            values.formUnion(discovered)
        }
    }

    private func cacheDirectoryAccess() -> (URL, Bool)? {
        let expected = systemCacheDirectory.standardizedFileURL
        if let data = defaults.data(forKey: Key.cacheBookmark) {
            var stale = false
            if let url = try? URL(
                resolvingBookmarkData: data,
                options: .withSecurityScope,
                relativeTo: nil,
                bookmarkDataIsStale: &stale
            ), url.standardizedFileURL == expected {
                let accessed = url.startAccessingSecurityScopedResource()
                if stale,
                   let refreshed = try? url.bookmarkData(
                    options: .withSecurityScope,
                    includingResourceValuesForKeys: nil,
                    relativeTo: nil) {
                    defaults.set(refreshed, forKey: Key.cacheBookmark)
                }
                return (url, accessed)
            }
        }
        guard FileManager.default.isReadableFile(atPath: expected.path),
              FileManager.default.isWritableFile(atPath: expected.path) else { return nil }
        return (expected, false)
    }

    private func currentCacheHashes() -> Set<String> {
        guard let protected = protectedOverrideURLs() else { return storedOwnedCacheHashes() }
        return Set(protected.filter(isGeneratedOverride).map(cacheHash(for:)))
    }

    private func cleanSystemCache(
        force: Bool,
        synchronously: Bool = false,
        report: Bool = false
    ) {
        guard supportsSystemCacheCleaning else {
            if report { presentCleanupResult(count: 0, bytes: 0) }
            return
        }
        if !force && !AppDelegate.shared.globalSettingsViewModel.settings
            .shouldAutomaticallyCleanWallpaperCache { return }
        let staleHashes = storedOwnedCacheHashes().subtracting(currentCacheHashes())
        if staleHashes.isEmpty {
            if report { presentCleanupResult(count: 0, bytes: 0) }
            return
        }
        guard let (cacheDirectory, accessed) = cacheDirectoryAccess() else {
            if report {
                DispatchQueue.main.async {
                    let alert = NSAlert()
                    alert.messageText = NSLocalizedString(
                        "无法保存壁纸缓存目录授权", comment: "")
                    alert.informativeText = NSLocalizedString(
                        "Mirage 无法保存对该目录的访问权限。", comment: "")
                    alert.addButton(withTitle: NSLocalizedString("确定", comment: ""))
                    alert.runModal()
                }
            } else if !staleHashes.isEmpty {
                promptForCacheAccess()
            }
            return
        }
        let operation = { [weak self] in
            guard let self else { return }
            defer {
                if accessed { cacheDirectory.stopAccessingSecurityScopedResource() }
            }
            self.fileLifecycleLock.lock()
            defer { self.fileLifecycleLock.unlock() }
            guard let references = DesktopWallpaperStore.read()?.referencedURLs else { return }
            let protected = references.union(self.storedInstalledOverrides().values)
                .union(self.storedPendingOverrides().values)
            let staleHashes = staleHashes.subtracting(protected.map(self.cacheHash(for:)))
            var removedCount = 0
            var removedBytes: Int64 = 0
            var matchedHashes: Set<String> = []
            var failedHashes: Set<String> = []
            if let urls = try? FileManager.default.contentsOfDirectory(
                at: cacheDirectory,
                includingPropertiesForKeys: [.fileSizeKey],
                options: .skipsHiddenFiles) {
                let hexadecimal = CharacterSet(charactersIn: "0123456789abcdef")
                for url in urls where url.pathExtension.lowercased() == "bmp" {
                    let name = url.deletingPathExtension().lastPathComponent
                    guard let separator = name.firstIndex(of: "-") else { continue }
                    let prefix = String(name[..<separator]).lowercased()
                    guard prefix.count == 64,
                          prefix.unicodeScalars.allSatisfy({ hexadecimal.contains($0) }),
                          staleHashes.contains(prefix) else { continue }
                    matchedHashes.insert(prefix)
                    let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize)
                        .map(Int64.init) ?? 0
                    do {
                        try FileManager.default.removeItem(at: url)
                        removedCount += 1
                        removedBytes += size
                    } catch {
                        failedHashes.insert(prefix)
                        NSLog("[Mirage] 清理 macOS 壁纸缓存失败: \(error.localizedDescription)")
                    }
                }
            }
            let completedHashes = matchedHashes.subtracting(failedHashes)
            if !completedHashes.isEmpty {
                self.updateOwnedCacheHashes { values in
                    values.subtract(completedHashes)
                }
            }
            if removedCount > 0 {
                NSLog("[Mirage] 已清理 \(removedCount) 个 macOS 壁纸缓存文件")
            }
            if report {
                self.presentCleanupResult(count: removedCount, bytes: removedBytes)
            }
        }
        if synchronously {
            ioQueue.sync(execute: operation)
        } else {
            ioQueue.async(execute: operation)
        }
    }

    private func presentCleanupResult(count: Int, bytes: Int64) {
        DispatchQueue.main.async {
            let size = ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
            let alert = NSAlert()
            alert.messageText = NSLocalizedString("壁纸缓存清理完成", comment: "")
            alert.informativeText = String(
                format: NSLocalizedString("已删除 %d 个缓存文件，释放 %@。", comment: ""),
                count,
                size)
            alert.addButton(withTitle: NSLocalizedString("确定", comment: ""))
            alert.runModal()
        }
    }

    private func promptForCacheAccess() {
        guard !cacheAccessPromptShown else { return }
        cacheAccessPromptShown = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            let alert = NSAlert()
            alert.messageText = NSLocalizedString("需要访问壁纸缓存", comment: "")
            alert.informativeText = NSLocalizedString(
                "macOS 26 不会自动清理壁纸缓存。Mirage 需要你授权后，才能删除自己产生且已不再使用的缓存。",
                comment: "")
            alert.addButton(withTitle: NSLocalizedString("授权访问", comment: ""))
            alert.addButton(withTitle: NSLocalizedString("稍后", comment: ""))
            alert.addButton(withTitle: NSLocalizedString("关闭自动清理", comment: ""))
            let response = alert.runModal()
            if response == .alertFirstButtonReturn {
                self.requestSystemCacheAccessAndClean()
            } else if response == .alertThirdButtonReturn {
                let viewModel = AppDelegate.shared.globalSettingsViewModel
                viewModel.settings.automaticWallpaperCacheCleaning = false
                viewModel.save()
            }
        }
    }

    private func cleanSystemCacheIfEnabled(synchronously: Bool = false) {
        cleanSystemCache(force: false, synchronously: synchronously)
    }

    func requestSystemCacheAccessAndClean() {
        guard supportsSystemCacheCleaning else {
            presentCleanupResult(count: 0, bytes: 0)
            return
        }
        if storedOwnedCacheHashes().subtracting(currentCacheHashes()).isEmpty {
            presentCleanupResult(count: 0, bytes: 0)
            return
        }
        if let (directory, accessed) = cacheDirectoryAccess() {
            if accessed {
                directory.stopAccessingSecurityScopedResource()
            }
            cleanSystemCache(force: true, report: true)
            return
        }
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = false
        panel.directoryURL = systemCacheDirectory.deletingLastPathComponent()
        panel.message = NSLocalizedString("请选择 Wallpaper Agent 的图像缓存目录。", comment: "")
        panel.prompt = NSLocalizedString("授权", comment: "")
        panel.begin { [weak self] response in
            guard response == .OK, let self, let selected = panel.url else { return }
            guard selected.standardizedFileURL == self.systemCacheDirectory.standardizedFileURL else {
                let alert = NSAlert()
                alert.messageText = NSLocalizedString("选择的目录不正确", comment: "")
                alert.informativeText = String(
                    format: NSLocalizedString("请选择以下目录：\n%@", comment: ""),
                    self.systemCacheDirectory.path)
                alert.addButton(withTitle: NSLocalizedString("确定", comment: ""))
                alert.runModal()
                return
            }
            guard let bookmark = try? selected.bookmarkData(
                options: .withSecurityScope,
                includingResourceValuesForKeys: nil,
                relativeTo: nil) else {
                let alert = NSAlert()
                alert.messageText = NSLocalizedString("无法保存壁纸缓存目录授权", comment: "")
                alert.informativeText = NSLocalizedString(
                    "Mirage 无法保存对该目录的访问权限。", comment: "")
                alert.addButton(withTitle: NSLocalizedString("确定", comment: ""))
                alert.runModal()
                return
            }
            self.defaults.set(bookmark, forKey: Key.cacheBookmark)
            self.defaults.synchronize()
            self.cleanSystemCache(force: true, report: true)
        }
    }

    @discardableResult
    private func setDesktopImage(_ url: URL, for screen: NSScreen,
                                 options: [NSWorkspace.DesktopImageOptionKey: Any] = [:]) -> Bool {
        fileLifecycleLock.lock()
        defer { fileLifecycleLock.unlock() }
        guard !capturesSuspended, !preserveForDynamicLockScreen, isUsablePicture(url) else { return false }
        unpublishedTargets.remove(url)
        registerOwnedCacheURL(url)
        do {
            try NSWorkspace.shared.setDesktopImageURL(url, for: screen, options: options)
            return true
        } catch {
            NSLog("[Mirage] 设置桌面图片失败: \(error.localizedDescription)")
            return false
        }
    }

    private func verifyDesktopImage(_ url: URL, forDisplay displayID: CGDirectDisplayID) {
        let space = activeSpace(for: displayID)
        verifyDesktopImage(url, forDisplay: displayID, space: space, key: backupKey(for: displayID, space: space))
    }

    private func verifyDesktopImage(_ url: URL, forDisplay displayID: CGDirectDisplayID,
                                    space: String?, key: String, attempt: Int = 0) {
        let delays: [TimeInterval] = [0.15, 0.3, 0.6, 1.0, 2.0]
        DispatchQueue.main.asyncAfter(deadline: .now() + delays[attempt]) { [weak self] in
            guard let self, !self.isTerminating, !self.isRestoring,
                  !self.capturesSuspended, !self.preserveForDynamicLockScreen,
                  self.storedPendingOverrides()[key] == url, self.activeSpace(for: displayID) == space,
                  let uuid = self.displayUUID(for: displayID) else { return }
            let confirmed = DesktopWallpaperStore.read()?.matches(url, for: uuid, in: space) == true
            if !confirmed, attempt + 1 < delays.count {
                self.verifyDesktopImage(url, forDisplay: displayID, space: space, key: key, attempt: attempt + 1)
                return
            }
            self.fileLifecycleLock.lock()
            if confirmed {
                var installed = self.storedInstalledOverrides()
                installed[key] = url
                self.saveInstalledOverrides(installed)
            } else {
                NSLog("[Mirage] %@ (%u)", NSLocalizedString("系统未确认壁纸覆盖结果", comment: ""), displayID)
            }
            var pending = self.storedPendingOverrides()
            pending.removeValue(forKey: key)
            self.savePendingOverrides(pending)
            self.fileLifecycleLock.unlock()
            self.schedulePrune()
            self.cleanSystemCacheIfEnabled()
            if let wallpaper = self.deferredCaptures.removeValue(forKey: displayID) {
                self.scheduleCapture(forDisplay: displayID, wallpaper: wallpaper)
            } else if self.notchRefreshDisplays.contains(displayID) {
                self.refreshNotchWallpaper(forDisplay: displayID)
            }
            if confirmed {
                Task { @MainActor in
                    DynamicLockScreenManager.shared.refreshDesktopFallback(forDisplay: displayID)
                }
            }
        }
    }

    // MARK: - Settings changes

    func didChangeNotchOptimization() {
        let originals = storedOriginalSnapshots()
        for screen in NSScreen.screens {
            guard let displayID = displayID(for: screen),
                  screen.safeAreaInsets.top > 0 || (originals[backupKey(for: displayID)]?.geometry.topInset ?? 0) > 0
            else { continue }
            refreshNotchWallpaper(forDisplay: displayID)
        }
    }

    private func refreshNotchWallpaper(forDisplay displayID: CGDirectDisplayID) {
        guard !isTerminating, !isRestoring, !capturesSuspended,
              let screen = screen(for: displayID) else { return }
        notchRefreshDisplays.insert(displayID)
        if let wallpaper = AppDelegate.shared.wallpaperViewModel.renderer.currentWallpaper(onDisplay: displayID) {
            scheduleCapture(forDisplay: displayID, wallpaper: wallpaper)
            return
        }
        guard mode == .persistent,
              let installed = installedURL(for: displayID),
              let uuid = displayUUID(for: displayID),
              DesktopWallpaperStore.read()?.matches(installed, for: uuid, in: activeSpace(for: displayID)) == true else { return }
        let geometry = captureGeometry(for: screen)
        let original = storedOriginalSnapshots()[backupKey(for: displayID)]
            ?? (installed.pathExtension == "heic" && isGeneratedOverride(installed)
                ? OriginalSnapshot(url: installed, wallpaperID: nil, geometry: geometry) : nil)
        guard let original, isUsablePicture(original.url) else { return }
        guard original.geometry.frame == geometry.frame,
              original.geometry.backingScaleFactor == geometry.backingScaleFactor else { return }
        pendingCapture.removeValue(forKey: displayID)?.cancel()
        let request = CaptureRequest(id: UUID(), wallpaperID: nil, geometry: geometry,
                                     space: activeSpace(for: displayID))
        captureRequests[displayID] = request
        captureGeometries[displayID] = geometry
        if let pending = storedPendingOverrides()[backupKey(for: displayID)] {
            verifyDesktopImage(pending, forDisplay: displayID)
            return
        }
        notchRefreshDisplays.remove(displayID)
        processSnapshot(original, forDisplay: displayID, wallpaper: nil, request: request, ownsSource: false)
    }

    /// ON  → keep overriding forever (and take a still right now).
    /// OFF → keep overriding for the rest of this run for tint consistency,
    ///       but owe a restore on quit.
    func didChangeEnabled(_ enabled: Bool) {
        if mode != .none {
            mode = enabled ? .persistent : .transient
        }
        guard enabled else { return }
        scheduleCaptureForAllScreens()
    }

    func didChangeCacheCleaningEnabled(_ enabled: Bool) {
        guard enabled else { return }
        cleanSystemCacheIfEnabled()
    }
}
