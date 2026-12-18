//
//  Mirage Wallpaper
//
//  Copyright © 2026 王孝慈. All rights reserved.
//

import AppKit
import CryptoKit
import Foundation

enum ScreenSaverDynamicLockScreenError: LocalizedError {
    case unavailable
    case notEnabled
    case noWallpaper
    case unsupportedWallpaper
    case storeUnavailable
    case invalidStore
    case conflict
    case restoreConflict

    var errorDescription: String? {
        switch self {
        case .unavailable: return L("屏保动态锁屏需要 macOS 14.2 或更高版本")
        case .notEnabled: return L("请先开启屏保动态锁屏并完成确认")
        case .noWallpaper: return L("请先播放一张壁纸")
        case .unsupportedWallpaper: return L("当前壁纸不能用作动态锁屏")
        case .storeUnavailable: return L("无法访问系统墙纸配置")
        case .invalidStore: return L("系统墙纸配置格式不受支持")
        case .conflict: return L("系统墙纸配置已被其他程序修改，请稍后重试")
        case .restoreConflict: return L("系统墙纸配置已被用户修改，Mirage 未覆盖当前设置")
        }
    }
}

@MainActor
final class ScreenSaverDynamicLockScreenManager: ObservableObject {
    static let shared = ScreenSaverDynamicLockScreenManager()

    @Published private(set) var isEnabled: Bool
    @Published var isConfirmationPresented = false
    @Published private(set) var recoveryErrorMessage: String?

    private let enabledKey = "Mirage.ScreenSaverDynamicLockScreen.Enabled"
    private let confirmationKey = "Mirage.ScreenSaverDynamicLockScreen.Confirmed"
    private let backupURL: URL
    private nonisolated var stateURL: URL { Self.desktopSlotStateURL }
    private let storeURL: URL
    private let saverProvider = "com.apple.wallpaper.choice.screen-saver"
    private let lockedKey = "Mirage.ScreenSaverDynamicLockScreen.Locked"
    private let deploymentQueue = DispatchQueue(label: "cn.laobamac.Mirage.screenSaverLockScreen.deployment", qos: .userInitiated)
    private let storeQueue = DispatchQueue(label: "cn.laobamac.Mirage.screenSaverLockScreen.store", qos: .userInitiated)
    private let generationLock = NSLock()
    private nonisolated(unsafe) var storeGeneration: UInt64 = 0
    private var configurationRequestID: UUID?
    private var recoveryTask: Task<Void, Never>?

    private nonisolated static let desktopSlotStateURL = FileManager.default
        .urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appending(path: "Mirage/dynamic-lock-screen-screen-saver-state.plist")

    nonisolated static var ownsDesktopSlots: Bool {
        FileManager.default.fileExists(atPath: desktopSlotStateURL.path)
    }

    private init() {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Mirage", isDirectory: true)
        backupURL = support.appendingPathComponent("dynamic-lock-screen-screen-saver-backup.plist")
        storeURL = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/com.apple.wallpaper/Store/Index.plist")
        if DynamicLockScreenModeStore.active == nil,
           UserDefaults.standard.bool(forKey: enabledKey) {
            DynamicLockScreenModeStore.activate(.screenSaver)
        }
        isEnabled = UserDefaults.standard.bool(forKey: enabledKey)
            && DynamicLockScreenModeStore.active == .screenSaver
        if isEnabled {
            ScreenSaverManager.shared.migrateDynamicLockScreenConfigurationIfNeeded()
        }
        recoverIfNeeded()
    }

    var isAvailable: Bool {
        if #available(macOS 14.2, *) { return true }
        return false
    }

    var hasConfirmedWarning: Bool {
        UserDefaults.standard.bool(forKey: confirmationKey)
    }

    var canUse: Bool {
        isAvailable && isEnabled && hasConfirmedWarning && isConfigured
    }

    var isLocked: Bool {
        UserDefaults.standard.bool(forKey: lockedKey)
    }

    var isConfigured: Bool {
        ScreenSaverManager.shared.configuredDynamicLockScreenWallpaperID() != nil
            && ScreenSaverManager.shared.isDynamicLockScreenInstalled
    }

    var configuredWallpaperTitle: String? {
        ScreenSaverManager.shared.configuredDynamicLockScreenWallpaperTitle()
    }

    func requestEnable() {
        guard isAvailable else { return }
        isConfirmationPresented = true
    }

    func confirmAndEnable(input: String) -> Bool {
        guard input == "我同意" || input.caseInsensitiveCompare("Agree") == .orderedSame else {
            return false
        }
        UserDefaults.standard.set(true, forKey: confirmationKey)
        isConfirmationPresented = false
        setEnabled(true)
        return true
    }

    func setEnabled(_ enabled: Bool) {
        if !enabled {
            configurationRequestID = nil
            isEnabled = false
            UserDefaults.standard.set(false, forKey: enabledKey)
            DynamicLockScreenModeStore.deactivate(.screenSaver)
            leaveLockedState()
            return
        }
        guard isAvailable else { return }
        guard hasConfirmedWarning else {
            requestEnable()
            return
        }
        DynamicLockScreenManager.shared.disableForModeSwitch()
        isEnabled = true
        UserDefaults.standard.set(true, forKey: enabledKey)
        DynamicLockScreenModeStore.activate(.screenSaver)
        ScreenSaverManager.shared.migrateDynamicLockScreenConfigurationIfNeeded()
        if !ScreenSaverManager.shared.isDynamicLockScreenInstalled {
            deploymentQueue.async {
                do {
                    try ScreenSaverManager.shared.installDynamicLockScreen()
                } catch {
                    NSLog("[Mirage] 安装方案 B 锁屏组件失败: %@", error.localizedDescription)
                }
            }
        }
        reassertIfEnabled()
    }

    func disableForModeSwitch() {
        guard isEnabled || DynamicLockScreenModeStore.active == .screenSaver else { return }
        configurationRequestID = nil
        isEnabled = false
        UserDefaults.standard.set(false, forKey: enabledKey)
        DynamicLockScreenModeStore.deactivate(.screenSaver)
        leaveLockedState()
    }

    func configureCurrentWallpaper(_ wallpaper: WEWallpaper,
                                   runtime: WallpaperRuntimeState,
                                   properties: [String: WEProjectProperty],
                                   fps: Int, sourceDisplay: DisplayKey? = nil) async throws {
        guard isAvailable, isEnabled, hasConfirmedWarning,
              DynamicLockScreenModeStore.active == .screenSaver else {
            throw ScreenSaverDynamicLockScreenError.notEnabled
        }
        guard wallpaper.isValid else { throw ScreenSaverDynamicLockScreenError.noWallpaper }
        guard wallpaper.kind.supportsDynamicLockScreen else {
            throw ScreenSaverDynamicLockScreenError.unsupportedWallpaper
        }
        if wallpaper.kind == .web && !WallpaperViewModel.isWallpaperPersistentlyTrusted(atPath: wallpaper.id) {
            throw DynamicLockScreenError.untrustedWebWallpaper
        }
        if sourceDisplay == nil { WallpaperFollowService.shared.beginManualConfiguration(.lockScreen) }
        let manager = ScreenSaverManager.shared
        let requestID = UUID()
        configurationRequestID = requestID
        defer {
            if configurationRequestID == requestID { configurationRequestID = nil }
        }
        let model = AppDelegate.shared.wallpaperViewModel
        await model.refreshScriptStorage(for: wallpaper, timeout: 0.35)
        guard configurationRequestID == requestID, isEnabled,
              DynamicLockScreenModeStore.active == .screenSaver, !Task.isCancelled else {
            throw CancellationError()
        }
        var runtime = runtime
        var properties = properties
        if let sourceDisplay {
            guard let current = model.state(for: sourceDisplay),
                  current.wallpaper.hasSamePresentation(as: wallpaper) else { throw CancellationError() }
            runtime = current.runtime
            properties = model.effectiveProperties(for: wallpaper, runtime: runtime)
        }
        let context = ScreenSaverManager.ConfigurationContext(
            wallpaperID: wallpaper.id, runtime: runtime, fps: fps, sourceDisplay: sourceDisplay)
        let prepared: ScreenSaverManager.PreparedLockScreenConfiguration
        do {
            prepared = try await withCheckedThrowingContinuation { continuation in
                deploymentQueue.async {
                    continuation.resume(with: Result {
                        let data = try ScreenSaverManager.prepareConfiguration(
                            with: wallpaper, runtime: runtime, properties: properties, context: context,
                            forDynamicLockScreen: true)
                        let manager = ScreenSaverManager.shared
                        let prepared = try manager.prepareLockScreenPublication(data)
                        if !manager.isDynamicLockScreenInstalled {
                            try manager.installDynamicLockScreen()
                        }
                        return prepared
                    })
                }
            }
        } catch {
            guard configurationRequestID == requestID, isEnabled,
                  DynamicLockScreenModeStore.active == .screenSaver, !Task.isCancelled else {
                throw CancellationError()
            }
            throw error
        }
        guard configurationRequestID == requestID, isEnabled,
              DynamicLockScreenModeStore.active == .screenSaver, !Task.isCancelled else {
            throw CancellationError()
        }
        try manager.configureLockScreen(with: prepared)
        AppDelegate.shared.wallpaperViewModel.saveRuntime()
        // An active lock host reloads through the configuration notification.
        // Reinstalling or restarting it on each playlist tick interrupts playback.
        if sourceDisplay == nil || !isLocked { reassertIfEnabled() }
    }

    func revokeWebLockScreen() {
        do {
            if try ScreenSaverManager.shared.revokeWebLockScreen() {
                leaveLockedState()
            }
        } catch {
            recoveryErrorMessage = error.localizedDescription
        }
    }

    func updateLoadFromMemory(_ enabled: Bool) {
        ScreenSaverManager.shared.updateLoadFromMemory(enabled, forDynamicLockScreen: true)
    }

    private nonisolated func nextStoreGeneration() -> UInt64 {
        generationLock.lock()
        defer { generationLock.unlock() }
        storeGeneration &+= 1
        return storeGeneration
    }

    private nonisolated func isCurrentStoreGeneration(_ generation: UInt64) -> Bool {
        generationLock.lock()
        defer { generationLock.unlock() }
        return storeGeneration == generation
    }

    func reassertIfEnabled() {
        guard isEnabled, DynamicLockScreenModeStore.active == .screenSaver else { return }
        guard ScreenSaverManager.shared.configuredDynamicLockScreenWallpaperID() != nil else { return }
        guard isScreenLocked() else { return }
        let generation = nextStoreGeneration()
        storeQueue.async { [self] in
            guard isCurrentStoreGeneration(generation), isScreenLocked() else { return }
            do {
                if !ScreenSaverManager.shared.isDynamicLockScreenInstalled {
                    try ScreenSaverManager.shared.installDynamicLockScreen()
                }
                guard isCurrentStoreGeneration(generation), isScreenLocked() else { return }
                try activateStore()
                try ScreenSaverManager.shared.restartForWallpaperStoreChange()
            } catch { NSLog("[Mirage] 屏保动态锁屏槽位恢复失败: %@", error.localizedDescription) }
        }
    }

    func enterLockedState(completion: (@MainActor (Bool) -> Void)? = nil) {
        guard isEnabled, DynamicLockScreenModeStore.active == .screenSaver,
              ScreenSaverManager.shared.configuredDynamicLockScreenWallpaperID() != nil else {
            completion?(false)
            return
        }
        recoveryTask?.cancel()
        recoveryTask = nil
        UserDefaults.standard.set(true, forKey: lockedKey)
        UserDefaults.standard.synchronize()
        let generation = nextStoreGeneration()
        storeQueue.async { [self] in
            guard isCurrentStoreGeneration(generation), isScreenLocked() else {
                Task { @MainActor [weak self] in
                    guard let self, self.isCurrentStoreGeneration(generation) else { return }
                    UserDefaults.standard.set(false, forKey: self.lockedKey)
                    UserDefaults.standard.synchronize()
                    completion?(false)
                }
                return
            }
            if storeContainsMirageDesktopChoice() {
                Task { @MainActor in completion?(true) }
                return
            }
            do {
                if !ScreenSaverManager.shared.isDynamicLockScreenInstalled {
                    try ScreenSaverManager.shared.installDynamicLockScreen()
                }
                guard isCurrentStoreGeneration(generation), isScreenLocked() else { return }
                try activateStore()
                guard isCurrentStoreGeneration(generation), isScreenLocked() else {
                    try? deactivate()
                    return
                }
                try ScreenSaverManager.shared.restartForWallpaperStoreChange()
                Task { @MainActor in completion?(true) }
            } catch {
                NSLog("[Mirage] 屏保动态锁屏进入失败: %@", error.localizedDescription)
                Task { @MainActor [weak self] in
                    self?.leaveLockedState()
                    completion?(false)
                }
            }
        }
    }

    @discardableResult
    func leaveLockedState(synchronous: Bool = false) -> Bool {
        recoveryTask?.cancel()
        recoveryTask = nil
        UserDefaults.standard.set(false, forKey: lockedKey)
        UserDefaults.standard.synchronize()
        let generation = nextStoreGeneration()
        if synchronous {
            var succeeded = true
            storeQueue.sync {
                do {
                    try deactivate()
                } catch {
                    succeeded = false
                    NSLog("[Mirage] 屏保动态锁屏恢复失败: %@", error.localizedDescription)
                }
            }
            if succeeded { recoveryErrorMessage = nil }
            return succeeded
        }
        storeQueue.async { [self] in
            guard isCurrentStoreGeneration(generation) else { return }
            do {
                try deactivate()
                Task { @MainActor [weak self] in
                    self?.recoveryErrorMessage = nil
                }
            } catch {
                NSLog("[Mirage] 屏保动态锁屏恢复失败: %@", error.localizedDescription)
                Task { @MainActor [weak self] in
                    guard let self, self.isCurrentStoreGeneration(generation) else { return }
                    self.recoveryErrorMessage = error.localizedDescription
                    self.scheduleRecovery()
                }
            }
        }
        return true
    }

    private func scheduleRecovery() {
        let generation = nextStoreGeneration()
        recoveryTask = Task { @MainActor [weak self] in
            for delay in [1, 2, 4] {
                do { try await Task.sleep(for: .seconds(delay)) } catch { return }
                guard let self, self.isCurrentStoreGeneration(generation), !self.isScreenLocked() else { return }
                let error: Error? = await withCheckedContinuation { continuation in
                    self.storeQueue.async {
                        guard self.isCurrentStoreGeneration(generation), !self.isScreenLocked() else {
                            continuation.resume(returning: nil)
                            return
                        }
                        do {
                            try self.deactivate()
                            continuation.resume(returning: nil)
                        } catch {
                            continuation.resume(returning: error)
                        }
                    }
                }
                guard self.isCurrentStoreGeneration(generation) else { return }
                if let error {
                    self.recoveryErrorMessage = error.localizedDescription
                    NSLog("[Mirage] 屏保动态锁屏恢复重试失败: %@", error.localizedDescription)
                } else {
                    self.recoveryErrorMessage = nil
                    self.recoveryTask = nil
                    return
                }
            }
            self?.recoveryTask = nil
        }
    }

    func applicationWillTerminate() {
        guard FileManager.default.fileExists(atPath: stateURL.path) else { return }
        _ = leaveLockedState(synchronous: true)
        recoveryTask?.cancel()
        recoveryTask = nil
    }

    private nonisolated func deactivate() throws {
        let fm = FileManager.default
        let ownedSlots = Self.ownsDesktopSlots
        defer {
            if ownedSlots, !Self.ownsDesktopSlots {
                DispatchQueue.main.async { DesktopOverrideService.shared.resumeStaticOverride() }
            }
        }
        guard fm.fileExists(atPath: backupURL.path) else {
            try? fm.removeItem(at: stateURL)
            return
        }
        let backup = try Data(contentsOf: backupURL)
        let current = try readStore()
        let backupObject = try decodeStore(backup)
        let restored = restoreMirageDesktopChoices(in: current, from: backupObject)
        if restored.replacements > 0 {
            try writeStore(try encodeStore(restored.value))
        } else if storeContainsMirageDesktopChoice(current) {
            throw ScreenSaverDynamicLockScreenError.restoreConflict
        }
        try ScreenSaverManager.shared.restartForWallpaperStoreChange()
        try? fm.removeItem(at: backupURL)
        try? fm.removeItem(at: stateURL)
    }

    private nonisolated func activateStore() throws {
        let fm = FileManager.default
        let currentData = try Data(contentsOf: storeURL)
        let current = try decodeStore(currentData)
        if storeContainsMirageDesktopChoice(current) { return }
        if fm.fileExists(atPath: stateURL.path) || fm.fileExists(atPath: backupURL.path) {
            throw ScreenSaverDynamicLockScreenError.conflict
        }
        let transformed = try transformStore(current)
        guard transformed.replacements > 0 else { throw ScreenSaverDynamicLockScreenError.invalidStore }
        try fm.createDirectory(at: backupURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try currentData.write(to: backupURL, options: .atomic)
        let transformedData = try encodeStore(transformed.value)
        let state: [String: Any] = [
            "version": 1,
            "backupSHA256": digest(currentData),
            "activeSHA256": digest(transformedData),
            "saverPath": ScreenSaverManager.shared.dynamicLockScreenInstalledURL
                .resolvingSymlinksInPath().path
        ]
        let stateData = try PropertyListSerialization.data(fromPropertyList: state, format: .binary, options: 0)
        try stateData.write(to: stateURL, options: .atomic)
        try writeStore(transformedData)
    }

    private nonisolated func transformStore(_ value: Any) throws -> (value: Any, replacements: Int) {
        var replacements = 0
        func visit(_ value: Any) -> Any {
            if let dictionary = value as? [String: Any] {
                var result = dictionary
                if let idle = dictionary["Idle"] as? [String: Any],
                   var desktop = dictionary["Desktop"] as? [String: Any],
                   let idleContent = idle["Content"] as? [String: Any] {
                    desktop["Content"] = screenSaverContent(from: idleContent)
                    result["Desktop"] = desktop
                    replacements += 1
                }
                for (key, nested) in result {
                    if key == "Desktop" { continue }
                    result[key] = visit(nested)
                }
                if let desktop = result["Desktop"] {
                    result["Desktop"] = visit(desktop)
                }
                return result
            }
            if let array = value as? [Any] { return array.map(visit) }
            return value
        }
        let transformed = visit(value)
        return (transformed, replacements)
    }

    private nonisolated func screenSaverContent(from idleContent: [String: Any]) -> [String: Any] {
        var content = idleContent
        let configuration: [String: Any] = [
            "module": ["relative": ScreenSaverManager.shared.dynamicLockScreenInstalledURL.absoluteString]
        ]
        let data = (try? PropertyListSerialization.data(
            fromPropertyList: configuration, format: .binary, options: 0)) ?? Data()
        content["Choices"] = [[
            "Configuration": data,
            "Files": [],
            "Provider": saverProvider
        ]]
        return content
    }

    private nonisolated func decodeStore(_ data: Data) throws -> Any {
        try PropertyListSerialization.propertyList(from: data, options: [], format: nil)
    }

    private nonisolated func encodeStore(_ value: Any) throws -> Data {
        try PropertyListSerialization.data(fromPropertyList: value, format: .binary, options: 0)
    }

    private nonisolated func readStore() throws -> Any {
        try decodeStore(Data(contentsOf: storeURL))
    }

    private nonisolated func writeStore(_ data: Data) throws {
        let directory = storeURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let temporary = directory.appendingPathComponent(".Index-\(UUID().uuidString).plist")
        try data.write(to: temporary, options: .atomic)
        if FileManager.default.fileExists(atPath: storeURL.path) {
            _ = try FileManager.default.replaceItemAt(storeURL, withItemAt: temporary)
        } else {
            try FileManager.default.moveItem(at: temporary, to: storeURL)
        }
    }

    private nonisolated func storeContainsMirageDesktopChoice() -> Bool {
        guard let value = try? readStore() else { return false }
        return storeContainsMirageDesktopChoice(value)
    }

    private nonisolated func storeContainsMirageDesktopChoice(_ value: Any) -> Bool {
        if let dictionary = value as? [String: Any] {
            if let desktop = dictionary["Desktop"] as? [String: Any],
               let content = desktop["Content"] as? [String: Any],
               let choices = content["Choices"] as? [[String: Any]],
               choices.contains(where: { choice in
                   guard choice["Provider"] as? String == saverProvider,
                         let configuration = choice["Configuration"] as? Data,
                         let object = try? PropertyListSerialization.propertyList(
                            from: configuration, options: [], format: nil) as? [String: Any],
                         let module = object["module"] as? [String: Any],
                         let path = module["relative"] as? String else { return false }
                   return isMirageSaverPath(path)
               }) {
                return true
            }
            return dictionary.values.contains { storeContainsMirageDesktopChoice($0) }
        }
        if let array = value as? [Any] { return array.contains { storeContainsMirageDesktopChoice($0) } }
        return false
    }

    private nonisolated func restoreMirageDesktopChoices(in current: Any, from backup: Any) -> (value: Any, replacements: Int) {
        var replacements = 0
        func visit(_ current: Any, _ backup: Any?) -> Any {
            if let currentDictionary = current as? [String: Any] {
                let backupDictionary = backup as? [String: Any]
                var result = currentDictionary
                if let desktop = currentDictionary["Desktop"] as? [String: Any],
                   isMirageDesktop(desktop),
                   let original = backupDictionary?["Desktop"] {
                    result["Desktop"] = original
                    replacements += 1
                }
                for (key, value) in result where key != "Desktop" {
                    result[key] = visit(value, backupDictionary?[key])
                }
                return result
            }
            if let currentArray = current as? [Any] {
                let backupArray = backup as? [Any]
                return currentArray.enumerated().map { index, value in
                    visit(value, backupArray.flatMap { index < $0.count ? $0[index] : nil })
                }
            }
            return current
        }
        return (visit(current, backup), replacements)
    }

    private nonisolated func isMirageDesktop(_ desktop: [String: Any]) -> Bool {
        guard let content = desktop["Content"] as? [String: Any],
              let choices = content["Choices"] as? [[String: Any]],
              choices.count == 1,
              let choice = choices.first,
              choice["Provider"] as? String == saverProvider,
              let configuration = choice["Configuration"] as? Data,
              let object = try? PropertyListSerialization.propertyList(
                  from: configuration, options: [], format: nil) as? [String: Any],
              let module = object["module"] as? [String: Any],
              let path = module["relative"] as? String else { return false }
        return isMirageSaverPath(path)
    }

    private nonisolated func isMirageSaverPath(_ path: String) -> Bool {
        guard let path = URL(string: path)?.standardizedFileURL.path else { return false }
        return path == ScreenSaverManager.shared.dynamicLockScreenInstalledURL.standardizedFileURL.path
            || path == ScreenSaverManager.shared.installedURL.standardizedFileURL.path
    }

    private nonisolated func digest(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    private func recoverIfNeeded() {
        guard FileManager.default.fileExists(atPath: stateURL.path) else {
            try? FileManager.default.removeItem(at: backupURL)
            return
        }
        defer {
            if !Self.ownsDesktopSlots {
                DispatchQueue.main.async { DesktopOverrideService.shared.resumeStaticOverride() }
            }
        }
        guard isEnabled, DynamicLockScreenModeStore.active == .screenSaver else {
            if storeContainsMirageDesktopChoice() {
                do { try deactivate() } catch { NSLog("[Mirage] 屏保动态锁屏恢复失败: %@", error.localizedDescription) }
            } else {
                try? FileManager.default.removeItem(at: stateURL)
                try? FileManager.default.removeItem(at: backupURL)
            }
            return
        }
        if !isScreenLocked(), let current = try? readStore() {
            if storeContainsMirageDesktopChoice(current) {
                do { try deactivate() } catch { NSLog("[Mirage] 屏保动态锁屏恢复失败: %@", error.localizedDescription) }
            } else {
                try? FileManager.default.removeItem(at: stateURL)
                try? FileManager.default.removeItem(at: backupURL)
            }
        }
    }

    private nonisolated func isScreenLocked() -> Bool {
        guard let session = CGSessionCopyCurrentDictionary() as? [String: Any] else { return false }
        for key in ["CGSSessionScreenIsLocked", "kCGSSessionScreenIsLocked"] {
            if let value = session[key] as? NSNumber { return value.boolValue }
            if let value = session[key] as? Bool { return value }
        }
        return false
    }
}
