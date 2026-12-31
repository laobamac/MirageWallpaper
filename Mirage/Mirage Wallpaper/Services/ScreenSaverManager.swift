import AppKit
import CryptoKit
import Darwin
import Foundation

enum MirageScreenSaverError: LocalizedError {
    case noWallpaper
    case unsupportedWallpaper
    case bundledSaverMissing
    case invalidConfiguration
    case invalidBundle
    case screenSaverHostDidNotTerminate
    case installationVerificationFailed
    case untrustedWebWallpaper

    var errorDescription: String? {
        switch self {
        case .noWallpaper: return L("请先播放一张壁纸")
        case .unsupportedWallpaper: return L("当前壁纸不能用作屏保")
        case .bundledSaverMissing: return L("App 内没有找到 Mirage 屏保组件")
        case .invalidConfiguration: return L("无法生成屏保配置")
        case .invalidBundle: return L("Mirage 屏保组件不完整")
        case .screenSaverHostDidNotTerminate: return L("无法结束旧的系统屏保进程，请稍后重试")
        case .installationVerificationFailed: return L("屏保安装校验失败")
        case .untrustedWebWallpaper: return L("请先在 Mirage 中信任此网页壁纸，再将它设为屏保")
        }
    }
}

final class ScreenSaverManager {
    static let shared = ScreenSaverManager()

    private let fm = FileManager.default
    private let configurationDirectory: URL?
    private let configurationQueue = DispatchQueue(label: "cn.laobamac.Mirage.screensaver.configuration", qos: .utility)
    private let configurationRequests = WallpaperConfigurationRequests()

    struct ConfigurationContext: Sendable {
        let positions: [String: WallpaperPosition]
        let selectedPosition: WallpaperPosition
        let fps: Int
        let enableHDRVideo: Bool
        let loadFromMemory: Bool
        let language: String
        var runtimeByDisplay: [String: WallpaperRenderSnapshot] = [:]
        var sourceDisplayKey: String? = nil
        var capturedAt = ProcessInfo.processInfo.systemUptime

        init(positions: [String: WallpaperPosition], selectedPosition: WallpaperPosition,
             fps: Int, enableHDRVideo: Bool, loadFromMemory: Bool, language: String) {
            self.positions = positions
            self.selectedPosition = selectedPosition
            self.fps = fps
            self.enableHDRVideo = enableHDRVideo
            self.loadFromMemory = loadFromMemory
            self.language = language
        }

        init(wallpaperID: String, runtime: WallpaperRuntimeState, fps: Int,
             sourceDisplay: DisplayKey? = nil) {
            let model = AppDelegate.shared.wallpaperViewModel
            let settings = AppDelegate.shared.globalSettingsViewModel.settings
            let positions = model.positions(for: wallpaperID)
            self.init(positions: positions,
                      selectedPosition: positions[(sourceDisplay ?? model.selectedDisplayKey).rawValue] ?? runtime.position,
                      fps: fps, enableHDRVideo: settings.shouldEnableHDRVideo,
                      loadFromMemory: (settings.wallpaperLoadSource ?? .disk) == .memory,
                      language: MirageLocalization.shared.locale.identifier)
            sourceDisplayKey = (sourceDisplay ?? model.selectedDisplayKey).rawValue
            runtimeByDisplay = model.renderSnapshots(for: wallpaperID)
        }
    }
    private let hostBundleIdentifiers = [
        "com.apple.ScreenSaver.Engine",
        "com.apple.ScreenSaver.Engine.legacyScreenSaver"
    ]
    private let wallpaperAgentBundleIdentifier = "com.apple.wallpaper.agent"
    private let fingerprintResourcePaths = [
        "Contents/Info.plist",
        "Contents/Resources/thumbnail.png",
        "Contents/Resources/thumbnail@2x.png"
    ]

    init(configurationDirectory: URL? = nil) {
        self.configurationDirectory = configurationDirectory
        if configurationDirectory == nil { migrateObsoleteDynamicLockScreenIfNeeded() }
    }

    var installedURL: URL {
        fm.homeDirectoryForCurrentUser.appending(path: "Library/Screen Savers/MirageScreenSaver.saver")
    }

    var configurationURL: URL {
        (configurationDirectory ?? fm.homeDirectoryForCurrentUser.appending(path: "Library/Application Support/Mirage"))
            .appending(path: "screensaver.json")
    }

    var dynamicLockScreenInstalledURL: URL {
        fm.homeDirectoryForCurrentUser.appending(
            path: "Library/Screen Savers/MirageDynamicLockScreen.saver")
    }

    private var obsoleteDotDynamicLockScreenInstalledURL: URL {
        fm.homeDirectoryForCurrentUser.appending(
            path: "Library/Screen Savers/.MirageDynamicLockScreen.saver")
    }

    private var hiddenDynamicLockScreenInstalledURL: URL {
        fm.homeDirectoryForCurrentUser.appending(
            path: "Library/Application Support/Mirage/Components/MirageDynamicLockScreen.saver")
    }

    private var wallpaperStoreURL: URL {
        fm.homeDirectoryForCurrentUser.appending(
            path: "Library/Application Support/com.apple.wallpaper/Store/Index.plist")
    }

    var dynamicLockScreenConfigurationURL: URL {
        (configurationDirectory ?? fm.homeDirectoryForCurrentUser.appending(path: "Library/Application Support/Mirage"))
            .appending(path: "dynamic-lock-screen-screensaver.json")
    }

    var isInstalled: Bool { fm.fileExists(atPath: installedURL.path) }

    var isDynamicLockScreenInstalled: Bool {
        fm.fileExists(atPath: dynamicLockScreenInstalledURL.path)
    }

    private func migrateObsoleteDynamicLockScreenIfNeeded() {
        let obsoleteURLs = [obsoleteDotDynamicLockScreenInstalledURL, hiddenDynamicLockScreenInstalledURL]
        let oldPaths = obsoleteURLs
            .map { $0.standardizedFileURL.path }
        var changed = false
        if let data = try? Data(contentsOf: wallpaperStoreURL),
           let value = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil) {
            func visit(_ value: Any) -> Any {
                if let dictionary = value as? [String: Any] {
                    var result = dictionary
                    if let configuration = dictionary["Configuration"] as? Data,
                       let object = try? PropertyListSerialization.propertyList(from: configuration, options: [], format: nil) as? [String: Any],
                       let module = object["module"] as? [String: Any],
                       let relative = module["relative"] as? String,
                       let path = URL(string: relative)?.standardizedFileURL.path,
                       oldPaths.contains(path) {
                        var updatedModule = module
                        updatedModule["relative"] = dynamicLockScreenInstalledURL.absoluteString
                        var updatedObject = object
                        updatedObject["module"] = updatedModule
                        if let updatedData = try? PropertyListSerialization.data(fromPropertyList: updatedObject, format: .binary, options: 0) {
                            result["Configuration"] = updatedData
                            changed = true
                        }
                    }
                    for (key, nested) in result { result[key] = visit(nested) }
                    return result
                }
                if let array = value as? [Any] { return array.map(visit) }
                return value
            }
            let updated = visit(value)
            if changed, let updatedData = try? PropertyListSerialization.data(fromPropertyList: updated, format: .binary, options: 0) {
                try? fm.createDirectory(at: wallpaperStoreURL.deletingLastPathComponent(), withIntermediateDirectories: true)
                try? updatedData.write(to: wallpaperStoreURL, options: .atomic)
            }
        }
        for url in obsoleteURLs
            where fm.fileExists(atPath: url.path) {
            do { try fm.removeItem(at: url) }
            catch { NSLog("[Mirage] 清理旧方案 B 锁屏组件失败: %@", error.localizedDescription) }
        }
    }

    func install() throws {
        guard let bundledURL = bundledSaverURL else { throw MirageScreenSaverError.bundledSaverMissing }
        try installComponent(
            bundledURL: bundledURL,
            installedURL: installedURL,
            bundleIdentifier: "cn.laobamac.Mirage.ScreenSaver",
            executableName: "MirageScreenSaver")
    }

    func installDynamicLockScreen() throws {
        guard let bundledURL = bundledDynamicLockScreenSaverURL else {
            throw MirageScreenSaverError.bundledSaverMissing
        }
        try installComponent(
            bundledURL: bundledURL,
            installedURL: dynamicLockScreenInstalledURL,
            bundleIdentifier: "cn.laobamac.Mirage.DynamicLockScreen",
            executableName: "MirageScreenSaver")
    }

    private func installComponent(bundledURL: URL, installedURL: URL,
                                  bundleIdentifier: String,
                                  executableName: String, restartWallpaperAgent: Bool = true) throws {
        WallpaperServiceCoordinator.lock.lock()
        defer { WallpaperServiceCoordinator.lock.unlock() }
        let directory = installedURL.deletingLastPathComponent()
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        let stagingURL = directory.appending(
            path: ".\(installedURL.deletingPathExtension().lastPathComponent)-\(UUID().uuidString).saver")
        defer { try? fm.removeItem(at: stagingURL) }
        try fm.copyItem(at: bundledURL, to: stagingURL)
        try recordHostApplication()
        let expectedFingerprint = try validatedFingerprint(
            of: stagingURL,
            bundleIdentifier: bundleIdentifier,
            executableName: executableName)

        // ScreenSaverEngine and its legacy extension keep the loaded bundle and
        // native dylibs mapped even after the bundle is replaced on disk. Stop
        // those hosts before the atomic swap so the next preview/activation is
        // forced to load the newly installed code.
        try terminateScreenSaverServices(restartWallpaperAgent: false)

        if fm.fileExists(atPath: installedURL.path) {
            _ = try fm.replaceItemAt(installedURL, withItemAt: stagingURL)
        } else {
            try fm.moveItem(at: stagingURL, to: installedURL)
        }
        guard try validatedFingerprint(
            of: installedURL,
            bundleIdentifier: bundleIdentifier,
            executableName: executableName) == expectedFingerprint else {
            throw MirageScreenSaverError.installationVerificationFailed
        }

        // WallpaperAgent owns the modern legacy-screen-saver extension and can
        // relaunch it immediately after ScreenSaverEngine exits. Restart the
        // complete service stack only after the verified swap, so any relaunched
        // host can map only the new executable and renderer dylib.
        try terminateScreenSaverServices(restartWallpaperAgent: restartWallpaperAgent)
    }

    func uninstall() throws {
        if fm.fileExists(atPath: installedURL.path) { try fm.removeItem(at: installedURL) }
        try terminateScreenSaverServices(restartWallpaperAgent: true)
    }

    func restartForWallpaperStoreChange() throws {
        try terminateScreenSaverServices(restartWallpaperAgent: true)
    }

    /// The screen saver is copied out of the app bundle, so replacing Mirage.app
    /// alone cannot update an already installed saver. Keep an existing user
    /// installation aligned with the newly updated app on the next launch.
    private func recordHostApplication() throws {
        let url = configurationURL.deletingLastPathComponent().appending(path: "screen-saver-host.json")
        let record = ["path": Bundle.main.bundleURL.standardizedFileURL.path,
                      "bundleIdentifier": Bundle.main.bundleIdentifier ?? "cn.laobamac.Mirage"]
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONSerialization.data(withJSONObject: record, options: .sortedKeys).write(to: url, options: .atomic)
    }

    func refreshInstalledVersionIfNeeded() -> Bool {
        if isInstalled || isDynamicLockScreenInstalled { try? recordHostApplication() }
        discardUnsupportedConfiguration()
        let saverUpdated = refreshInstalledComponent(
            installedURL: installedURL,
            bundledURL: bundledSaverURL,
            bundleIdentifier: "cn.laobamac.Mirage.ScreenSaver",
            executableName: "MirageScreenSaver",
            displayName: "屏保组件")
        let lockScreenUpdated = refreshInstalledComponent(
            installedURL: dynamicLockScreenInstalledURL,
            bundledURL: bundledDynamicLockScreenSaverURL,
            bundleIdentifier: "cn.laobamac.Mirage.DynamicLockScreen",
            executableName: "MirageScreenSaver",
            displayName: "方案 B 锁屏组件")
        return saverUpdated || lockScreenUpdated
    }

    private func refreshInstalledComponent(
        installedURL: URL,
        bundledURL: URL?,
        bundleIdentifier: String,
        executableName: String,
        displayName: String
    ) -> Bool {
        guard fm.fileExists(atPath: installedURL.path),
              let bundledURL,
              let bundledBundle = Bundle(url: bundledURL),
              let bundledBuild = bundledBundle.object(
                forInfoDictionaryKey: "CFBundleVersion") as? String else { return false }
        do {
            let bundledFingerprint = try validatedFingerprint(
                of: bundledURL,
                bundleIdentifier: bundleIdentifier,
                executableName: executableName)
            if let installedFingerprint = try? validatedFingerprint(
                of: installedURL,
                bundleIdentifier: bundleIdentifier,
                executableName: executableName),
               installedFingerprint == bundledFingerprint {
                return false
            }
            try installComponent(bundledURL: bundledURL, installedURL: installedURL,
                                 bundleIdentifier: bundleIdentifier, executableName: executableName,
                                 restartWallpaperAgent: false)
            NSLog("[Mirage] 已将已安装%@更新至构建 %@", displayName, bundledBuild)
            return true
        } catch {
            NSLog("[Mirage] 更新已安装%@失败: %@", displayName, error.localizedDescription)
            return false
        }
    }

    private func validatedFingerprint(of saverURL: URL, bundleIdentifier: String,
                                      executableName: String) throws -> String {
        guard let bundle = Bundle(url: saverURL),
              bundle.bundleIdentifier == bundleIdentifier,
              bundle.object(forInfoDictionaryKey: "CFBundleVersion") as? String != nil else {
            throw MirageScreenSaverError.invalidBundle
        }

        var hasher = SHA256()
        let paths = fingerprintResourcePaths + ["Contents/MacOS/\(executableName)"]
        for relativePath in paths {
            let fileURL = saverURL.appending(path: relativePath)
            guard fm.isReadableFile(atPath: fileURL.path) else {
                throw MirageScreenSaverError.invalidBundle
            }
            hasher.update(data: Data(relativePath.utf8))
            hasher.update(data: try Data(contentsOf: fileURL, options: [.mappedIfSafe]))
        }
        let codeResourcesPath = "Contents/_CodeSignature/CodeResources"
        let codeResourcesURL = saverURL.appending(path: codeResourcesPath)
        if fm.isReadableFile(atPath: codeResourcesURL.path) {
            hasher.update(data: Data(codeResourcesPath.utf8))
            hasher.update(data: try Data(
                contentsOf: codeResourcesURL, options: [.mappedIfSafe]))
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    private func terminateScreenSaverServices(restartWallpaperAgent: Bool) throws {
        WallpaperServiceCoordinator.lock.lock()
        defer { WallpaperServiceCoordinator.lock.unlock() }
        let identifiers = restartWallpaperAgent
            ? hostBundleIdentifiers + [wallpaperAgentBundleIdentifier]
            : hostBundleIdentifiers
        let running = identifiers.flatMap {
            NSRunningApplication.runningApplications(withBundleIdentifier: $0)
        }
        guard !running.isEmpty else { return }

        running.forEach { _ = $0.terminate() }
        if waitForTermination(of: running, timeout: 2) { return }

        running.filter { !hasExited($0) }.forEach {
            if !$0.forceTerminate() {
                _ = Darwin.kill($0.processIdentifier, SIGKILL)
            }
        }
        guard waitForTermination(of: running, timeout: 2) else {
            throw MirageScreenSaverError.screenSaverHostDidNotTerminate
        }
    }

    private func waitForTermination(of applications: [NSRunningApplication],
                                    timeout: TimeInterval) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if applications.allSatisfy(hasExited) { return true }
            Thread.sleep(forTimeInterval: 0.05)
        }
        return applications.allSatisfy(hasExited)
    }

    private func hasExited(_ application: NSRunningApplication) -> Bool {
        if application.isTerminated { return true }
        guard application.processIdentifier > 0 else { return true }
        return Darwin.kill(application.processIdentifier, 0) == -1 && errno == ESRCH
    }

    func beginConfigurationRequest() -> UUID { configurationRequests.begin() }

    func cancelConfigurationRequest(_ id: UUID) { configurationRequests.cancel(id) }

    func configure(with wallpaper: WEWallpaper, runtime: WallpaperRuntimeState,
                   properties: [String: WEProjectProperty], fps: Int,
                   forDynamicLockScreen: Bool = false,
                   context: ConfigurationContext? = nil, requestID: UUID? = nil) throws {
        let snapshot = context ?? ConfigurationContext(wallpaperID: wallpaper.id, runtime: runtime, fps: fps)
        try configurationQueue.sync {
            let targetURL = forDynamicLockScreen ? dynamicLockScreenConfigurationURL : configurationURL
            if let existing = supportedConfigurationObject(at: targetURL),
               existing["configurationSession"] as? String == WallpaperRenderSnapshot.configurationSession,
               let configuredAt = existing["configuredAt"] as? Double, configuredAt > snapshot.capturedAt {
                throw CancellationError()
            }
            let data = try preparePublication(Self.prepareConfiguration(with: wallpaper, runtime: runtime,
                properties: properties, context: snapshot, forDynamicLockScreen: forDynamicLockScreen),
                forDynamicLockScreen: forDynamicLockScreen)
            if let requestID {
                try configurationRequests.perform(requestID) {
                    try commitConfiguration(data, forDynamicLockScreen: forDynamicLockScreen)
                }
            } else {
                try commitConfiguration(data, forDynamicLockScreen: forDynamicLockScreen)
            }
        }
    }

    func configure(with data: Data, forDynamicLockScreen: Bool) throws {
        try configurationQueue.sync {
            let prepared = try preparePublication(data, forDynamicLockScreen: forDynamicLockScreen)
            try commitConfiguration(prepared, forDynamicLockScreen: forDynamicLockScreen)
        }
    }

    struct PreparedLockScreenConfiguration {
        fileprivate let data: Data
        fileprivate let webWallpaperID: String?
    }

    func prepareLockScreenPublication(_ input: Data) throws -> PreparedLockScreenConfiguration {
        try configurationQueue.sync {
            let data = try preparePublication(input, forDynamicLockScreen: true)
            let object = try JSONSerialization.jsonObject(with: data) as? [String: Any]
            let id = object?["kind"] as? String == "web" ? object?["wallpaperID"] as? String : nil
            return PreparedLockScreenConfiguration(data: data, webWallpaperID: id)
        }
    }

    func configureLockScreen(with prepared: PreparedLockScreenConfiguration) throws {
        try configurationQueue.sync {
            if let id = prepared.webWallpaperID, !WallpaperViewModel.isWallpaperPersistentlyTrusted(atPath: id) {
                throw DynamicLockScreenError.untrustedWebWallpaper
            }
            var data = prepared.data
            if var object = try JSONSerialization.jsonObject(with: data) as? [String: Any],
               object["kind"] as? String == "scene" {
                object["sceneBackend"] = GlobalSettings.savedSceneBackend.rawValue
                data = try JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys])
            }
            try commitConfiguration(data, forDynamicLockScreen: true)
        }
    }

    func refreshReplacedPictures(_ replacements: [String: WEWallpaper]) {
        configurationQueue.sync {
            for dynamic in [false, true] {
                let url = dynamic ? dynamicLockScreenConfigurationURL : configurationURL
                guard var object = supportedConfigurationObject(at: url),
                      let id = object["wallpaperID"] as? String, let wallpaper = replacements[id],
                      wallpaper.presentationIsValid, wallpaper.kind == .image || wallpaper.kind == .video,
                      object["kind"] as? String == wallpaper.kind.rawValue else { continue }
                let entry = wallpaper.resolvedEntryURL
                object["entryPath"] = entry.path
                object["playableEntryPath"] = Self.playableVideoCacheURL(for: entry).path
                object["pictureRevision"] = wallpaper.project.preview
                do {
                    let data = try JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys])
                    try commitConfiguration(data, forDynamicLockScreen: dynamic)
                } catch {
                    NSLog("[Mirage] Screen saver image update failed: %@", error.localizedDescription)
                }
            }
        }
    }

    func updateRuntimeIfConfigured(wallpaper: WEWallpaper, runtime: WallpaperRuntimeState,
                                   properties: [String: WEProjectProperty], context: ConfigurationContext) {
        configurationQueue.sync {
            let targets: [(Bool, [String: Any])] = [false, true].compactMap { dynamic in
                let url = dynamic ? dynamicLockScreenConfigurationURL : configurationURL
                guard let object = supportedConfigurationObject(at: url),
                      object["wallpaperID"] as? String == wallpaper.id,
                      (object["configurationSession"] as? String != WallpaperRenderSnapshot.configurationSession ||
                       (object["configuredAt"] as? Double ?? 0) <= context.capturedAt) else { return nil }
                return (dynamic, object)
            }
            guard !targets.isEmpty else { return }
            let resolved = WallpaperViewModel.resolveProperties(properties, for: wallpaper)
            for (target, object) in targets {
                do {
                    try writeConfiguration(with: wallpaper, runtime: runtime, properties: resolved,
                                           context: context, forDynamicLockScreen: target,
                                           preservingSettingsFrom: object)
                } catch {
                    NSLog("[Mirage] Screen saver configuration update failed: %@", error.localizedDescription)
                }
            }
        }
    }

    private func writeConfiguration(with wallpaper: WEWallpaper, runtime: WallpaperRuntimeState,
                                    properties: [String: WEProjectProperty], context: ConfigurationContext,
                                    forDynamicLockScreen: Bool,
                                    preservingSettingsFrom existing: [String: Any]? = nil) throws {
        let data = try preparePublication(Self.prepareConfiguration(with: wallpaper, runtime: runtime, properties: properties,
            context: context, forDynamicLockScreen: forDynamicLockScreen, preservingSettingsFrom: existing),
            forDynamicLockScreen: forDynamicLockScreen)
        try commitConfiguration(data, forDynamicLockScreen: forDynamicLockScreen)
    }

    static func prepareConfiguration(with wallpaper: WEWallpaper, runtime: WallpaperRuntimeState,
                                     properties: [String: WEProjectProperty], context: ConfigurationContext,
                                     forDynamicLockScreen: Bool = false,
                                     preservingSettingsFrom existing: [String: Any]? = nil) throws -> Data {
        guard wallpaper.isValid else { throw MirageScreenSaverError.noWallpaper }
        guard wallpaper.kind.supportsDynamicLockScreen else {
            throw MirageScreenSaverError.unsupportedWallpaper
        }
        if wallpaper.kind == .web {
            if forDynamicLockScreen {
                guard WallpaperViewModel.isWallpaperPersistentlyTrusted(atPath: wallpaper.id) else {
                    throw DynamicLockScreenError.untrustedWebWallpaper
                }
            } else if !WallpaperViewModel.isWallpaperTrusted(wallpaper) {
                throw MirageScreenSaverError.untrustedWebWallpaper
            }
        }

        let rawPropertyValues = WallpaperPropertyEncoding.values(properties)
        let storedStorage = WallpaperRenderSnapshot.storedScriptStorage(for: wallpaper)
        let sourceSnapshot = context.sourceDisplayKey.flatMap { context.runtimeByDisplay[$0] }
        var runtimes = context.runtimeByDisplay
        for key in runtimes.keys where runtimes[key]?.scriptStorage == nil {
            runtimes[key]?.scriptStorage = storedStorage
        }

        var object: [String: Any] = [
            "version": 1,
            "configuredAt": existing?["configuredAt"] ?? context.capturedAt,
            "configurationSession": existing?["configurationSession"] ?? WallpaperRenderSnapshot.configurationSession,
            "wallpaperID": wallpaper.id,
            "title": wallpaper.project.title,
            "kind": wallpaper.kind.rawValue,
            "entryPath": wallpaper.resolvedEntryURL.path,
            "playableEntryPath": playableVideoCacheURL(for: wallpaper.resolvedEntryURL).path,
            "rawProperties": sourceSnapshot?.rawProperties.mapValues(\.foundationValue) ?? rawPropertyValues,
            "colorAdjustment": (sourceSnapshot?.colorAdjustment ?? runtime.colorAdjustment).dictionary,
            "speed": sourceSnapshot?.speed ?? (runtime.speed.isFinite && runtime.speed > 0 ? runtime.speed : 1),
            "scriptStorage": sourceSnapshot?.scriptStorage ?? storedStorage,
            "runtimeByDisplay": runtimes.mapValues(\.dictionary),
            "fps": min(max(context.fps, 10), 60),
            "fillMode": sourceSnapshot?.fillMode ?? runtime.fillMode.rawValue,
            "followsDefaultFillMode": sourceSnapshot?.followsDefaultFillMode ?? runtime.followsDefaultFillMode,
            "blurPortraitImages": sourceSnapshot?.blurPortraitImages ?? runtime.blurPortraitImages,
            "position": context.selectedPosition.dictionary,
            "positionsByDisplay": context.positions.mapValues(\.dictionary),
            "enableHDRVideo": context.enableHDRVideo,
            "loadFromMemory": context.loadFromMemory,
            "language": context.language,
            "hostApplicationPath": Bundle.main.bundleURL.standardizedFileURL.path
        ]
        if wallpaper.kind == .scene { object["sceneBackend"] = GlobalSettings.savedSceneBackend.rawValue }
        if wallpaper.kind == .image || wallpaper.project.file == "animation.mp4" {
            object["pictureRevision"] = wallpaper.project.preview
        }
        if let source = context.sourceDisplayKey { object["sourceDisplayKey"] = source }
        if wallpaper.kind == .web {
            guard let entry = PathContainment.containedURLPreservingShape(wallpaper.project.file,
                                                                          in: wallpaper.renderDirectory) else {
                throw MirageScreenSaverError.invalidConfiguration
            }
            object["entryPath"] = entry.path
            object["renderDirectory"] = wallpaper.renderDirectory.path
            object["assetOverlayDirectories"] = wallpaper.assetOverlayDirectories.map(\.path)
            object["webTrusted"] = true
            object.removeValue(forKey: "playableEntryPath")
            if forDynamicLockScreen, !wallpaper.project.preview.isEmpty,
               let preview = PathContainment.containedURLPreservingShape(wallpaper.project.preview,
                                                                         in: wallpaper.wallpaperDirectory),
               (try? preview.resolvingSymlinksInPath().resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true {
                object["webPreviewPath"] = preview.path
            }
        }
        if let existing {
            var savedRuntimes = existing["runtimeByDisplay"] as? [String: Any] ?? [:]
            savedRuntimes.merge(runtimes.mapValues(\.dictionary)) { _, latest in latest }
            object["runtimeByDisplay"] = savedRuntimes
            if let source = existing["sourceDisplayKey"] as? String {
                object["sourceDisplayKey"] = source
                if source != context.sourceDisplayKey {
                    for key in ["rawProperties", "fillMode", "position", "speed", "scriptStorage", "colorAdjustment", "followsDefaultFillMode", "blurPortraitImages"] {
                        object[key] = existing[key]
                    }
                }
            }
            for key in ["fps", "enableHDRVideo", "loadFromMemory", "language"] {
                if let value = existing[key] { object[key] = value }
            }
        }
        guard JSONSerialization.isValidJSONObject(object) else { throw MirageScreenSaverError.invalidConfiguration }
        return try JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys])
    }

    private func preparePublication(_ data: Data, forDynamicLockScreen: Bool) throws -> Data {
        guard var object = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw MirageScreenSaverError.invalidConfiguration
        }
        if object["kind"] as? String == "web" {
            guard object["webTrusted"] as? Bool == true else { throw MirageScreenSaverError.untrustedWebWallpaper }
            if forDynamicLockScreen {
                guard let id = object["wallpaperID"] as? String,
                      WallpaperViewModel.isWallpaperPersistentlyTrusted(atPath: id) else {
                    throw DynamicLockScreenError.untrustedWebWallpaper
                }
            }
            object = try ScreenSaverWebResources.prepare(object,
                cache: configurationURL.deletingLastPathComponent().appending(path: "WebScreenSaverResources"))
            return try JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys])
        }
        return data
    }

    private func commitConfiguration(_ data: Data, forDynamicLockScreen: Bool) throws {
        let targetURL = forDynamicLockScreen
            ? dynamicLockScreenConfigurationURL
            : configurationURL
        try fm.createDirectory(at: targetURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        if (try? Data(contentsOf: targetURL)) == data { return }
        try data.write(to: targetURL, options: .atomic)
        notifyConfigurationChanged(forDynamicLockScreen: forDynamicLockScreen)
    }

    private func notifyConfigurationChanged(forDynamicLockScreen: Bool) {
        DistributedNotificationCenter.default().postNotificationName(
            Notification.Name("cn.laobamac.Mirage.screensaver.configurationChanged"),
            object: forDynamicLockScreen ? "lock" : "saver", userInfo: nil, deliverImmediately: true)
    }

    func updateLoadFromMemory(_ enabled: Bool, forDynamicLockScreen: Bool = false) {
        updateConfigurationValues(["loadFromMemory": enabled], forDynamicLockScreen: forDynamicLockScreen)
    }

    func updateGlobalSettings(_ settings: GlobalSettings, languageIdentifier: String) {
        let values: [String: Any] = [
            "fps": min(max(Int(settings.fps), 10), 60),
            "enableHDRVideo": settings.shouldEnableHDRVideo,
            "loadFromMemory": (settings.wallpaperLoadSource ?? .disk) == .memory,
            "language": languageIdentifier
        ]
        updateConfigurationValues(values, forDynamicLockScreen: false, layout: settings)
        updateConfigurationValues(values, forDynamicLockScreen: true, layout: settings)
    }

    private func updateConfigurationValues(_ values: [String: Any], forDynamicLockScreen: Bool,
                                           layout: GlobalSettings? = nil) {
        configurationQueue.async { [self] in
            let targetURL = forDynamicLockScreen
                ? dynamicLockScreenConfigurationURL
                : configurationURL
            guard var object = supportedConfigurationObject(at: targetURL) else { return }
            object.merge(values) { _, latest in latest }
            if let layout, object["kind"] as? String == "scene" {
                object["sceneBackend"] = layout.effectiveSceneBackend.rawValue
            }
            if let layout, let kind = object["kind"] as? String, kind == "image" || kind == "video" {
                func update(_ state: inout [String: Any]) {
                    if state["followsDefaultFillMode"] as? Bool == true {
                        state["fillMode"] = layout.effectiveDefaultFillMode.rawValue
                    }
                    if kind == "image" { state["blurPortraitImages"] = layout.shouldBlurPortraitImages }
                }
                update(&object)
                if var states = object["runtimeByDisplay"] as? [String: [String: Any]] {
                    for key in states.keys { update(&states[key, default: [:]]) }
                    object["runtimeByDisplay"] = states
                }
            }
            guard JSONSerialization.isValidJSONObject(object),
                  let updated = try? JSONSerialization.data(
                    withJSONObject: object, options: [.prettyPrinted, .sortedKeys])
            else { return }
            do { try commitConfiguration(updated, forDynamicLockScreen: forDynamicLockScreen) }
            catch { NSLog("[Mirage] Screen saver configuration update failed: %@", error.localizedDescription) }
        }
    }

    func flushConfigurationUpdates() {
        configurationQueue.sync {}
    }

    func configuredWallpaperID() -> String? {
        supportedConfigurationObject(at: configurationURL)?["wallpaperID"] as? String
    }

    func configuredDynamicLockScreenWallpaperID() -> String? {
        supportedConfigurationObject(at: dynamicLockScreenConfigurationURL)?["wallpaperID"] as? String
    }

    func remapPersistedPaths(_ mappings: [String: String]) {
        configurationQueue.sync {
            guard !mappings.isEmpty else { return }
            let remapper = WallpaperPathRemapper(mappings)
            for url in [configurationURL, dynamicLockScreenConfigurationURL] {
                guard let data = try? Data(contentsOf: url),
                      let object = try? JSONSerialization.jsonObject(with: data) else { continue }
                func remap(_ value: Any) -> Any {
                    if let string = value as? String { return remapper.path(string) }
                    if let array = value as? [Any] { return array.map(remap) }
                    if let dictionary = value as? [String: Any] {
                        return dictionary.mapValues(remap)
                    }
                    return value
                }
                let remapped = remap(object)
                guard JSONSerialization.isValidJSONObject(remapped),
                      let encoded = try? JSONSerialization.data(
                        withJSONObject: remapped, options: [.prettyPrinted, .sortedKeys]) else { continue }
                try? encoded.write(to: url, options: .atomic)
            }

        }
    }

    private static func playableVideoCacheURL(for source: URL) -> URL {
        let path = source.resolvingSymlinksInPath().path
        let digest = SHA256.hash(data: Data(path.utf8))
        let name = digest.map { String(format: "%02x", $0) }.joined() + ".mp4"
        return FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appending(path: "Mirage/VideoCache", directoryHint: .isDirectory)
            .appending(path: name)
    }

    func configuredWallpaperTitle() -> String? {
        supportedConfigurationObject(at: configurationURL)?["title"] as? String
    }

    func configuredDynamicLockScreenWallpaperTitle() -> String? {
        supportedConfigurationObject(at: dynamicLockScreenConfigurationURL)?["title"] as? String
    }

    func revokeWebLockScreen() throws -> Bool {
        try configurationQueue.sync {
            guard let object = supportedConfigurationObject(at: dynamicLockScreenConfigurationURL),
                  object["kind"] as? String == "web" else { return false }
            try fm.removeItem(at: dynamicLockScreenConfigurationURL)
            notifyConfigurationChanged(forDynamicLockScreen: true)
            return true
        }
    }

    func migrateDynamicLockScreenConfigurationIfNeeded() {
        configurationQueue.sync {
            guard supportedConfigurationObject(at: dynamicLockScreenConfigurationURL) == nil,
                  let source = supportedConfigurationObject(at: configurationURL), source["kind"] as? String != "web",
                  let data = try? Data(contentsOf: configurationURL) else { return }
            try? fm.createDirectory(
                at: dynamicLockScreenConfigurationURL.deletingLastPathComponent(),
                withIntermediateDirectories: true)
            try? data.write(to: dynamicLockScreenConfigurationURL, options: .atomic)

        }
    }

    private func supportedConfigurationObject(at url: URL) -> [String: Any]? {
        guard let data = try? Data(contentsOf: url),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let kind = object["kind"] as? String,
              kind == WallpaperKind.image.rawValue || kind == WallpaperKind.video.rawValue || kind == WallpaperKind.scene.rawValue ||
                (kind == WallpaperKind.web.rawValue && object["webTrusted"] as? Bool == true)
        else { return nil }
        return object
    }

    private func discardUnsupportedConfiguration() {
        configurationQueue.sync {
            for url in [configurationURL, dynamicLockScreenConfigurationURL] {
                if fm.fileExists(atPath: url.path),
                   supportedConfigurationObject(at: url) == nil {
                    try? fm.removeItem(at: url)
                }
            }

        }
    }

    func openSystemSettings() {
        // On macOS 14, Screen Saver is a section of Wallpaper settings.  The
        // standalone ScreenSaver-Settings extension can fall back to General
        // instead of navigating to the intended System Settings page.
        if let url = URL(string: "x-apple.systempreferences:com.apple.Wallpaper-Settings.extension") {
            NSWorkspace.shared.open(url)
        }
    }

    private var bundledSaverURL: URL? {
        bundledURL(named: "MirageScreenSaver.saver")
    }

    private var bundledDynamicLockScreenSaverURL: URL? {
        let name = "MirageDynamicLockScreen.saver"
        let candidates = [
            Bundle.main.resourceURL?.appending(path: "Screen Savers/\(name)"),
            Bundle.main.resourceURL?.appending(path: name)
        ]
        return candidates.compactMap { $0 }.first { fm.fileExists(atPath: $0.path) }
    }

    private func bundledURL(named name: String) -> URL? {
        let candidates = [
            Bundle.main.resourceURL?.appending(path: "Mirage Components/\(name)"),
            Bundle.main.resourceURL?.appending(path: "Screen Savers/\(name)"),
            Bundle.main.resourceURL?.appending(path: name)
        ]
        return candidates.compactMap { $0 }.first { fm.fileExists(atPath: $0.path) }
    }
}
