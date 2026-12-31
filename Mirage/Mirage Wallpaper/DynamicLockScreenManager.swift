//
//  Mirage Wallpaper
//
//  Copyright © 2026 王孝慈. All rights reserved.
//

import AVFoundation
import AppKit
import CryptoKit
import Darwin
import Foundation
import ImageIO

private final class MiragePreviewCancellation: @unchecked Sendable {
    private let lock = NSLock()
    private var action: (() -> Void)?
    private var cancelled = false

    func install(_ action: @escaping () -> Void) {
        lock.lock()
        let shouldCancel = cancelled
        if !shouldCancel { self.action = action }
        lock.unlock()
        if shouldCancel { action() }
    }

    func cancel() {
        lock.lock()
        cancelled = true
        let action = self.action
        self.action = nil
        lock.unlock()
        action?()
    }
}

struct DynamicLockScreenDisplayConfiguration: Codable {
    let displayID: UInt32
    let wallpaperID: String
    let title: String
    let kind: String
    let renderDirectory: String
    let entryPath: String
    var previewPath: String?
    var desktopFallbackPath: String?
    var systemFallbackPath: String?
    var rawProperties: [String: AnyCodableValue]
    let fps: Int
    var fillMode: String
    var followsDefaultFillMode: Bool? = nil
    var blurPortraitImages: Bool? = nil
    var position: WallpaperPosition? = nil
    var loadFromMemory: Bool?
    var sceneBackend: SceneBackend? = nil
    var renderedPreviewPath: String? = nil
    var displayKey: String? = nil
    var speed: Float? = nil
    var colorAdjustment: WallpaperColorAdjustment? = nil
    var scriptStorage: [String: String]? = nil
    var runtimeRevision: UUID? = nil
    var renderedPreviewRevision: UUID? = nil
    var assetOverlayDirectories: [String]? = nil
    var webResourceMappings: [String: String]? = nil
    var webTrusted: Bool? = nil
}

struct DynamicLockScreenConfiguration: Codable {
    let version: Int
    var enabled: Bool?
    var displays: [String: DynamicLockScreenDisplayConfiguration]
    var configuredAt: TimeInterval? = nil
    var configurationSession: String? = nil
}

enum AnyCodableValue: Codable, Equatable, Sendable {
    case string(String)
    case number(Double)
    case bool(Bool)
    case object([String: AnyCodableValue])
    case array([AnyCodableValue])
    case null

    var foundationValue: Any {
        switch self {
        case .string(let value): return value
        case .number(let value): return value
        case .bool(let value): return value
        case .object(let value): return value.mapValues(\.foundationValue)
        case .array(let value): return value.map(\.foundationValue)
        case .null: return NSNull()
        }
    }

    init(_ value: Any) {
        switch value {
        case let value as String: self = .string(value)
        case let value as NSString: self = .string(value as String)
        case let value as Bool: self = .bool(value)
        case let value as NSNumber: self = .number(value.doubleValue)
        case let value as [String: Any]: self = .object(value.mapValues(AnyCodableValue.init))
        case let value as [Any]: self = .array(value.map(AnyCodableValue.init))
        default: self = .null
        }
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() { self = .null; return }
        if let value = try? container.decode(Bool.self) { self = .bool(value); return }
        if let value = try? container.decode(Double.self) { self = .number(value); return }
        if let value = try? container.decode(String.self) { self = .string(value); return }
        if let value = try? container.decode([String: AnyCodableValue].self) { self = .object(value); return }
        self = .array(try container.decode([AnyCodableValue].self))
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .string(let value): try container.encode(value)
        case .number(let value): try container.encode(value)
        case .bool(let value): try container.encode(value)
        case .object(let value): try container.encode(value)
        case .array(let value): try container.encode(value)
        case .null: try container.encodeNil()
        }
    }
}

@MainActor
final class DynamicLockScreenManager: ObservableObject {
    static let shared = DynamicLockScreenManager()

    @Published private(set) var isEnabled: Bool
    @Published var isConfirmationPresented = false
    @Published private(set) var registrationErrorMessage: String?
    @Published private(set) var connectionState = ConnectionState.disabled

    enum ConnectionState {
        case disabled, needsWallpaper, preparing, awaitingSystemSettings, awaitingSelection, connected, ready, failed
    }

    nonisolated static let enabledKey = "Mirage.DynamicLockScreen.Enabled"
    private let confirmationKey = "Mirage.DynamicLockScreen.Confirmed"
    private let appGroupID = MirageLockBridge.groupID
    private let configurationName = "dynamic-lock-screen.json"
    private let registeredExtensionFingerprintKey =
        "Mirage.DynamicLockScreen.RegisteredExtensionFingerprint"
    private let wallpaperServices = WallpaperServiceCoordinator()
    private let extensionRequests = WallpaperExtensionRequest()
    private var requiresSettingsAcknowledgement = false
    private var activeProbe: (probe: MirageLockProbe, identity: WallpaperExtensionIdentity, container: URL)?
    private var lastMismatchRecovery: TimeInterval?
    private let configurationUpdates = CoalescingWorkQueue(label: "cn.laobamac.Mirage.dynamicLockScreen.configuration")
    private let statusUpdates = CoalescingWorkQueue(label: "cn.laobamac.Mirage.dynamicLockScreen.status")
    private let configurationLock = NSRecursiveLock()
    private let deploymentQueue = DispatchQueue(label: "cn.laobamac.Mirage.dynamicLockScreen.deployment", qos: .userInitiated)
    private let previewQueue = DispatchQueue(label: "cn.laobamac.Mirage.dynamicLockScreen.preview", qos: .utility)
    private var configurationRequestID: UUID?
    private var previewTask: Task<Void, Never>?
    private var previewRequestID: UUID?
    private var restorationTask: Task<Void, Never>?
    private var restorationRequestID: UUID?
    private var previewFailure: String?
    private var previewRecoveryPending = false
    private var cleanedPreviewDigest: String?

    struct DisplaySnapshot: Sendable {
        let displayID: UInt32
        let fallbackSource: URL?
        let systemFallbackSource: URL?
        let position: WallpaperPosition
        var renderedPreviewSource: URL? = nil
        var displayKey: String? = nil
        var runtime: WallpaperRenderSnapshot? = nil
        var runtimeRevision: UUID? = nil
        var previewIsProvisional: Bool = false
        var previewSceneBackend: SceneBackend? = nil
    }

    struct PreparedConfiguration {
        let stagingRoot: URL
        let root: URL
        let sceneBackend: SceneBackend?
        var data: Data
    }

    struct WallpaperDeployment: Sendable {
        let root: URL
        let renderDirectory: URL
        let entryURL: URL
        var web: ScreenSaverWebResources.Deployment?
    }

    private init() {
        let storedEnabled = UserDefaults.standard.bool(forKey: Self.enabledKey)
        isEnabled = storedEnabled
            && (DynamicLockScreenModeStore.active == nil
                || DynamicLockScreenModeStore.active == .extensionMode)
        if DynamicLockScreenModeStore.active == nil, isEnabled {
            DynamicLockScreenModeStore.activate(.extensionMode)
        }
        connectionState = isEnabled ? .needsWallpaper : .disabled
        CFNotificationCenterAddObserver(CFNotificationCenterGetDarwinNotifyCenter(),
            Unmanaged.passUnretained(self).toOpaque(), { _, object, _, _, _ in
                guard let object else { return }
                let manager = Unmanaged<DynamicLockScreenManager>.fromOpaque(object).takeUnretainedValue()
                Task { @MainActor in manager.refreshConnectionStatus() }
            }, MirageLockBridge.statusNotification as CFString, nil, .deliverImmediately)
        CFNotificationCenterAddObserver(CFNotificationCenterGetDarwinNotifyCenter(),
            Unmanaged.passUnretained(self).toOpaque(), { _, object, _, _, _ in
                guard let object else { return }
                let manager = Unmanaged<DynamicLockScreenManager>.fromOpaque(object).takeUnretainedValue()
                Task { @MainActor in
                    manager.previewRecoveryPending = true
                    manager.resumePreviewRecoveryIfNeeded()
                }
            }, MirageLockBridge.unlockedNotification as CFString, nil, .deliverImmediately)
    }

    var connectionStatusMessage: String {
        switch connectionState {
        case .disabled: return L("动态锁屏已关闭")
        case .needsWallpaper: return L("已启用，请设置锁屏壁纸")
        case .preparing: return L("正在连接动态锁屏")
        case .awaitingSystemSettings: return L("请打开系统墙纸设置以载入动态锁屏")
        case .awaitingSelection: return L("动态锁屏已载入，请在系统墙纸设置中选择 Mirage")
        case .connected: return L("动态锁屏已连接，等待画面就绪")
        case .ready: return L("动态锁屏已就绪")
        case .failed: return L("动态锁屏恢复失败")
        }
    }

    var canRetryConnection: Bool {
        switch connectionState {
        case .awaitingSystemSettings, .awaitingSelection, .connected, .failed: return true
        default: return false
        }
    }

    func prepareAtLaunch() {
        if !isEnabled { clearConfiguration() }
        wallpaperServices.prepare(refresh: { ScreenSaverManager.shared.refreshInstalledVersionIfNeeded() },
                                  restart: { try ScreenSaverManager.shared.restartForWallpaperStoreChange() })
        if isEnabled { setEnabled(true) }
        if restorationTask == nil { wallpaperServices.finishLaunch() }
    }

    var isAvailable: Bool {
        if #available(macOS 26.0, *) { return true }
        return false
    }

    var hasConfirmedWarning: Bool {
        UserDefaults.standard.bool(forKey: confirmationKey)
    }

    var canUse: Bool {
        isAvailable && isEnabled && hasConfirmedWarning
            && DynamicLockScreenModeStore.active == .extensionMode
            && sharedContainerURL != nil
    }

    var isConfigured: Bool {
        guard let url = configurationURL,
              let data = try? Data(contentsOf: url),
              let configuration = try? JSONDecoder().decode(DynamicLockScreenConfiguration.self, from: data) else { return false }
        return configuration.enabled != false && !configuration.displays.isEmpty && configuration.displays.values.allSatisfy {
            Self.supports($0)
        }
    }

    var configurationURL: URL? {
        sharedContainerURL?.appendingPathComponent(configurationName)
    }

    var configuredWallpaperTitle: String? {
        guard let url = configurationURL,
              let data = try? Data(contentsOf: url),
              let configuration = try? JSONDecoder().decode(DynamicLockScreenConfiguration.self, from: data) else { return nil }
        return configuration.displays.values.first?.title
    }

    func requestEnable() {
        guard isAvailable else { return }
        isConfirmationPresented = true
    }

    func confirmAndEnable(input: String) -> Bool {
        guard input == "我同意" || input.caseInsensitiveCompare("Agree") == .orderedSame else { return false }
        UserDefaults.standard.set(true, forKey: confirmationKey)
        isConfirmationPresented = false
        setEnabled(true)
        return true
    }

    func setEnabled(_ enabled: Bool) {
        guard enabled else {
            let wasEnabled = isEnabled
            isEnabled = false
            UserDefaults.standard.set(false, forKey: Self.enabledKey)
            DynamicLockScreenModeStore.deactivate(.extensionMode)
            extensionRequests.cancel()
            requiresSettingsAcknowledgement = false
            activeProbe = nil
            connectionState = .disabled
            registrationErrorMessage = nil
            clearConfiguration()
            if wasEnabled {
                DesktopOverrideService.shared.resumeStaticOverride()
            }
            return
        }
        guard hasConfirmedWarning else {
            requestEnable()
            return
        }
        guard isAvailable else { return }
        ScreenSaverDynamicLockScreenManager.shared.disableForModeSwitch()
        DynamicLockScreenModeStore.activate(.extensionMode)
        isEnabled = true
        UserDefaults.standard.set(true, forKey: Self.enabledKey)
        restoreConfigurationAndRegister()
    }

    func disableForModeSwitch() {
        guard isEnabled || DynamicLockScreenModeStore.active == .extensionMode else { return }
        setEnabled(false)
    }

    func configureCurrentWallpaper(_ wallpaper: WEWallpaper,
                                   runtime: WallpaperRuntimeState,
                                   properties: [String: WEProjectProperty],
                                   fps: Int,
                                   displayIDs: [UInt32], sourceDisplay: DisplayKey? = nil) async throws {
        guard canUse else { throw DynamicLockScreenError.notEnabled }
        guard wallpaper.isValid else { throw DynamicLockScreenError.noWallpaper }
        guard wallpaper.kind.supportsDynamicLockScreen else {
            throw DynamicLockScreenError.unsupportedWallpaper
        }
        try Self.validateWebTrust(for: wallpaper)
        guard let container = sharedContainerURL else { throw DynamicLockScreenError.appGroupUnavailable }
        let interruptedRecovery = restorationTask != nil
        restorationTask?.cancel()
        restorationTask = nil
        restorationRequestID = nil
        previewTask?.cancel()
        previewTask = nil
        previewRequestID = nil
        if sourceDisplay == nil { WallpaperFollowService.shared.beginManualConfiguration(.lockScreen) }
        let requestID = UUID()
        configurationRequestID = requestID
        var committed = false
        defer {
            if configurationRequestID == requestID {
                configurationRequestID = nil
                if !committed, interruptedRecovery, canUse {
                    restoreConfigurationAndRegister()
                } else {
                    resumePreviewRecoveryIfNeeded()
                }
            }
        }
        let model = AppDelegate.shared.wallpaperViewModel
        await model.refreshScriptStorage(for: wallpaper, timeout: 0.35)
        guard configurationRequestID == requestID, canUse, !Task.isCancelled else { throw CancellationError() }
        var runtime = runtime
        var properties = properties
        if let sourceDisplay {
            guard let current = model.state(for: sourceDisplay),
                  current.wallpaper.hasSamePresentation(as: wallpaper) else { throw CancellationError() }
            runtime = current.runtime
            properties = model.effectiveProperties(for: wallpaper, runtime: runtime)
        }
        let positions = model.positions(for: wallpaper.id)
        let snapshots = model.renderSnapshots(for: wallpaper.id)
        let displays = Array(Set(displayIDs)).map { displayID in
            let displayKey = DisplayRegistry.shared.info(forDisplay: displayID)?.key.rawValue
            return DisplaySnapshot(
                displayID: displayID,
                fallbackSource: DesktopOverrideService.shared.dynamicLockScreenFallbackURL(forDisplay: displayID),
                systemFallbackSource: DesktopOverrideService.shared.dynamicLockScreenSystemFallbackURL(forDisplay: displayID),
                position: displayKey.flatMap { positions[$0] } ?? (sourceDisplay == nil ? .center : runtime.position),
                displayKey: displayKey,
                runtime: displayKey.flatMap { snapshots[$0] })
        }
        let loadFromMemory = (AppDelegate.shared.globalSettingsViewModel.settings.wallpaperLoadSource ?? .disk) == .memory
        let previewDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("mirage-lock-preview-\(UUID().uuidString)", isDirectory: true)
        defer { previewQueue.async { try? FileManager.default.removeItem(at: previewDirectory) } }
        let resolvedRuntime = runtime
        let resolvedProperties = properties
        async let deploymentTask: WallpaperDeployment = withCheckedThrowingContinuation { continuation in
            deploymentQueue.async {
                continuation.resume(with: Result { try Self.deploy(wallpaper: wallpaper, in: container) })
            }
        }
        async let capturedTask = captureFastPreviews(for: wallpaper, runtime: resolvedRuntime, properties: resolvedProperties,
                                                     displays: displays, directory: previewDirectory)
        let stagedDeployment: WallpaperDeployment
        do {
            stagedDeployment = try await deploymentTask
        } catch {
            _ = await capturedTask
            guard configurationRequestID == requestID, canUse, !Task.isCancelled else { throw CancellationError() }
            MirageLogService.shared.append("Lock screen preview/deployment: \(error.localizedDescription)",
                                           source: "wallpaper-extension")
            throw error
        }
        defer {
            if !committed {
                deploymentQueue.async { try? FileManager.default.removeItem(at: stagedDeployment.root) }
            }
        }
        let captured = await capturedTask
        guard configurationRequestID == requestID, canUse, !Task.isCancelled else { throw CancellationError() }
        try Self.validateWebTrust(for: wallpaper)
        var prepared: PreparedConfiguration
        do {
            prepared = try await withCheckedThrowingContinuation { continuation in
                deploymentQueue.async {
                    continuation.resume(with: Result {
                        try Self.prepareConfiguration(wallpaper, runtime: runtime, properties: properties,
                                                      fps: fps, displays: captured,
                                                      loadFromMemory: loadFromMemory, container: container,
                                                      using: stagedDeployment)
                    })
                }
            }
        } catch {
            guard configurationRequestID == requestID, canUse, !Task.isCancelled else {
                throw CancellationError()
            }
            MirageLogService.shared.append("Lock screen preview/deployment: \(error.localizedDescription)",
                                           source: "wallpaper-extension")
            throw error
        }
        defer {
            if !committed {
                deploymentQueue.async { [prepared] in
                    try? FileManager.default.removeItem(at: prepared.stagingRoot)
                    try? FileManager.default.removeItem(at: prepared.root)
                }
            }
        }
        guard configurationRequestID == requestID, canUse, !Task.isCancelled else {
            throw CancellationError()
        }
        try Self.validateWebTrust(for: wallpaper)
        var provisionalIDs = Set(captured.filter(\.previewIsProvisional).map(\.displayID))
        if let preparedBackend = prepared.sceneBackend {
            let backend = AppDelegate.shared.globalSettingsViewModel.savedSettings.effectiveSceneBackend
            let stale = Set(captured.lazy.filter {
                !$0.previewIsProvisional && $0.previewSceneBackend != backend
            }.map(\.displayID))
            if preparedBackend != backend || !stale.isEmpty {
                var configuration = try JSONDecoder().decode(DynamicLockScreenConfiguration.self, from: prepared.data)
                for (key, var record) in configuration.displays {
                    record.sceneBackend = backend
                    if stale.contains(record.displayID) { record.runtimeRevision = UUID() }
                    configuration.displays[key] = record
                }
                provisionalIDs.formUnion(stale)
                prepared.data = try JSONEncoder().encode(configuration)
            }
        }
        try commitConfiguration(prepared, in: container)
        committed = true
        previewFailure = nil
        notifyConfigurationChanged()
        cleanupDesktopFallbacks()
        DesktopOverrideService.shared.scheduleCaptureForAllScreens()
        if sourceDisplay == nil || connectionState == .failed || activeProbe == nil {
            registerExtension()
        }
        if !provisionalIDs.isEmpty, let configurationURL,
           let committedConfig = try? JSONDecoder().decode(DynamicLockScreenConfiguration.self, from: prepared.data) {
            let provisionalRecords = committedConfig.displays.values
                .filter { provisionalIDs.contains($0.displayID) }
                .sorted { $0.displayID < $1.displayID }
            if let first = provisionalRecords.first {
                let previewSource = (first.kind == "web" ? (try? Self.deployedWallpaper(for: first)) : nil) ?? wallpaper
                let provisionalSnapshots = provisionalRecords.map(Self.previewSnapshot)
                startPreviewUpdate(for: previewSource, runtime: runtime, properties: properties,
                                   fps: first.fps, displays: provisionalSnapshots, loadFromMemory: loadFromMemory,
                                   deployment: prepared.root, configurationURL: configurationURL,
                                   initialDelay: .zero)
            }
        }
        for (key, snapshot) in model.renderSnapshots(for: wallpaper.id) {
            guard let id = DisplayRegistry.shared.displayID(for: DisplayKey(rawValue: key)) else { continue }
            updateRuntime(snapshot, wallpaper: wallpaper, displayKey: key, displayID: id)
        }
    }

    private func startPreviewUpdate(for wallpaper: WEWallpaper, runtime: WallpaperRuntimeState,
                                    properties: [String: WEProjectProperty], fps: Int,
                                    displays: [DisplaySnapshot], loadFromMemory: Bool,
                                    deployment: URL, configurationURL: URL,
                                    initialDelay: Duration = .milliseconds(500)) {
        previewTask?.cancel()
        let requestID = UUID()
        previewRequestID = requestID
        previewTask = Task { @MainActor [weak self] in
            guard let self else { return }
            defer {
                if previewRequestID == requestID {
                    previewRequestID = nil
                    previewTask = nil
                    resumePreviewRecoveryIfNeeded()
                }
            }
            if initialDelay > .zero {
                do { try await Task.sleep(for: initialDelay) } catch { return }
            }
            let directory = FileManager.default.temporaryDirectory
                .appendingPathComponent("mirage-lock-preview-\(UUID().uuidString)", isDirectory: true)
            defer { previewQueue.async { try? FileManager.default.removeItem(at: directory) } }
            for attempt in 0..<2 {
                do {
                    let captured = await capturePreviews(for: wallpaper, runtime: runtime, properties: properties,
                                                         fps: fps, displays: displays, loadFromMemory: loadFromMemory,
                                                         directory: directory)
                    try Task.checkCancellation()
                    let updated = try await publishCapturedPreviews(captured, deployment: deployment,
                        configurationURL: configurationURL, wallpaperID: wallpaper.id, fillMode: runtime.fillMode)
                    if updated {
                        previewFailure = nil
                        MirageLockBridge.post(MirageLockBridge.previewNotification)
                    }
                    return
                } catch is CancellationError {
                    return
                } catch {
                    guard !Task.isCancelled else { return }
                    if attempt == 0 {
                        do { try await Task.sleep(for: .seconds(2)) } catch { return }
                    } else {
                        reportPreviewFailure(error)
                    }
                }
            }
        }
    }

    private func publishCapturedPreviews(_ displays: [DisplaySnapshot], deployment: URL,
                                        configurationURL: URL, wallpaperID: String, fillMode: FillMode) async throws -> Bool {
        let lock = configurationLock
        return try await withCheckedThrowingContinuation { continuation in
            previewQueue.async {
                continuation.resume(with: Result {
                    let images = try displays.map { display -> (DisplaySnapshot, Data) in
                        guard let source = display.renderedPreviewSource,
                              let data = Self.renderedPreviewData(source: source) else {
                            MirageLogService.shared.append("Preview decoding failed for display \(display.displayID): \(display.renderedPreviewSource?.path ?? "no captured frame")",
                                                           source: "wallpaper-extension")
                            throw DynamicLockScreenError.previewUnavailable
                        }
                        return (display, data)
                    }
                    lock.lock()
                    defer { lock.unlock() }
                    return try Self.publishPreviews(images, deployment: deployment,
                        configurationURL: configurationURL, wallpaperID: wallpaperID, fillMode: fillMode)
                })
            }
        }
    }

    nonisolated static func publishPreviews(_ images: [(DisplaySnapshot, Data)], deployment: URL,
                                            configurationURL: URL, wallpaperID: String, fillMode: FillMode) throws -> Bool {
        let data = try Data(contentsOf: configurationURL)
        var configuration = try JSONDecoder().decode(DynamicLockScreenConfiguration.self, from: data)
        guard configuration.enabled != false else { return false }
        let previousPaths = Set(configuration.displays.values.compactMap(\.renderedPreviewPath))
        var updated = false
        for (snapshot, image) in images {
            let key = "display-\(snapshot.displayID)"
            guard var display = configuration.displays[key],
                  display.wallpaperID == wallpaperID,
                  display.fillMode == (snapshot.runtime?.fillMode ?? fillMode.rawValue),
                  display.runtimeRevision == snapshot.runtimeRevision,
                  (display.position ?? .center) == snapshot.position,
                  (display.colorAdjustment ?? .init()) == (snapshot.runtime?.colorAdjustment ?? .init()),
                  URL(fileURLWithPath: display.renderDirectory).deletingLastPathComponent().standardizedFileURL
                    == deployment.standardizedFileURL else { continue }
            guard let source = CGImageSourceCreateWithData(image as CFData, nil),
                  CGImageSourceCreateImageAtIndex(source, 0, nil) != nil else {
                throw DynamicLockScreenError.previewUnavailable
            }
            let url = renderedPreviewURL(displayID: snapshot.displayID, data: image, in: deployment)
            try image.write(to: url, options: .atomic)
            display.previewPath = url.path
            display.renderedPreviewPath = url.path
            display.renderedPreviewRevision = snapshot.runtimeRevision
            configuration.displays[key] = display
            updated = true
        }
        if updated {
            try JSONEncoder().encode(configuration).write(to: configurationURL, options: .atomic)
            let currentPaths = Set(configuration.displays.values.compactMap(\.renderedPreviewPath))
            for path in previousPaths.subtracting(currentPaths) {
                let url = URL(fileURLWithPath: path)
                guard url.deletingLastPathComponent().standardizedFileURL == deployment.standardizedFileURL,
                      url.lastPathComponent.hasPrefix("rendered-preview-"),
                      url.pathExtension == "png" || url.pathExtension == "jpg" else { continue }
                try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: path)
            }
        }
        return updated
    }

    private nonisolated static func cleanupPreviews(in deployment: URL, configuration: DynamicLockScreenConfiguration) {
        let referenced = Set(configuration.displays.values.flatMap { [$0.renderedPreviewPath, $0.previewPath].compactMap { $0 } })
        let cutoff = Date().addingTimeInterval(-300)
        let files = (try? FileManager.default.contentsOfDirectory(at: deployment,
            includingPropertiesForKeys: [.contentModificationDateKey], options: .skipsHiddenFiles)) ?? []
        for file in files where file.lastPathComponent.hasPrefix("rendered-preview-")
            && (file.pathExtension == "png" || file.pathExtension == "jpg") {
            guard !referenced.contains(file.path),
                  let modified = try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate,
                  modified < cutoff else { continue }
            try? FileManager.default.removeItem(at: file)
        }
    }

    private func canReuseActiveRenderer(for wallpaper: WEWallpaper, display: DisplaySnapshot,
                                        runtime: WallpaperRuntimeState,
                                        properties: [String: WEProjectProperty]) -> Bool {
        guard let key = display.displayKey.map(DisplayKey.init(rawValue:)),
              let active = AppDelegate.shared.wallpaperViewModel.state(for: key),
              active.wallpaper.id == wallpaper.id else { return false }
        if wallpaper.kind == .scene {
            guard let displayID = DisplayRegistry.shared.displayID(for: key),
                  AppDelegate.shared.wallpaperViewModel.renderer.sceneBackend(onDisplay: displayID) ==
                    AppDelegate.shared.globalSettingsViewModel.savedSettings.effectiveSceneBackend else { return false }
        }
        let colorAdjustment = display.runtime?.colorAdjustment ?? runtime.colorAdjustment
        guard active.runtime.colorAdjustment == colorAdjustment else { return false }
        if wallpaper.kind != .web {
            let fillMode = display.runtime.flatMap { FillMode(rawValue: $0.fillMode) } ?? runtime.fillMode
            let speed = display.runtime?.speed ?? runtime.speed
            guard active.runtime.position == display.position,
                  active.runtime.fillMode == fillMode,
                  active.runtime.blurPortraitImages == (display.runtime?.blurPortraitImages ?? runtime.blurPortraitImages),
                  active.runtime.speed == speed else { return false }
        }
        let targetProperties = display.runtime?.rawProperties
            ?? WallpaperPropertyEncoding.values(properties).mapValues(AnyCodableValue.init)
        let activeProperties = WallpaperPropertyEncoding.values(
            AppDelegate.shared.wallpaperViewModel.effectiveProperties(for: wallpaper, runtime: active.runtime)
        ).mapValues(AnyCodableValue.init)
        return activeProperties == targetProperties
    }

    private func captureFastPreviews(for wallpaper: WEWallpaper, runtime: WallpaperRuntimeState,
                                     properties: [String: WEProjectProperty],
                                     displays: [DisplaySnapshot],
                                     directory: URL) async -> [DisplaySnapshot] {
        guard (try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)) != nil else {
            return displays
        }
        let renderer = AppDelegate.shared.wallpaperViewModel.renderer
        return await withTaskGroup(of: DisplaySnapshot.self) { group in
            for display in displays {
                group.addTask { @MainActor in
                    var result = display
                    guard !Task.isCancelled else { return result }
                    let captureDisplayID = display.displayKey.flatMap {
                        DisplayRegistry.shared.displayID(for: DisplayKey(rawValue: $0))
                    } ?? display.displayID
                    if self.canReuseActiveRenderer(for: wallpaper, display: display, runtime: runtime, properties: properties) {
                        let backend = renderer.sceneBackend(onDisplay: captureDisplayID)
                        let url = directory.appendingPathComponent("display-\(display.displayID).heic")
                        let captured = await withCheckedContinuation { continuation in
                            renderer.snapshot(onDisplay: captureDisplayID, path: url.path, timeout: 0.45) {
                                continuation.resume(returning: $0)
                            }
                        }
                        if captured {
                            result.renderedPreviewSource = url
                            result.previewIsProvisional = false
                            result.previewSceneBackend = backend
                            return result
                        }
                    }
                    result.previewIsProvisional = true
                    let fallbackURL = directory.appendingPathComponent("provisional-\(display.displayID).jpg")
                    let quick = await withCheckedContinuation { continuation in
                        self.previewQueue.async {
                            continuation.resume(returning: Self.createQuickPreview(for: wallpaper, to: fallbackURL))
                        }
                    }
                    result.renderedPreviewSource = quick
                    return result
                }
            }
            var results: [DisplaySnapshot] = []
            for await result in group { results.append(result) }
            return results
        }
    }

    private nonisolated static func createQuickPreview(for wallpaper: WEWallpaper, to url: URL) -> URL? {
        if wallpaper.kind == .video, writeQuickVideoFrame(from: playableEntryURL(for: wallpaper), to: url) {
            return url
        }
        let preview = wallpaper.previewURL
        if (try? preview.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true,
           let source = CGImageSourceCreateWithURL(preview as CFURL, nil),
           CGImageSourceGetCount(source) > 0 {
            return preview
        }
        if writePlaceholderPreview(to: url) { return url }
        return nil
    }

    private nonisolated static func writeQuickVideoFrame(from source: URL, to url: URL) -> Bool {
        guard FileManager.default.isReadableFile(atPath: source.path) else { return false }
        let asset = AVURLAsset(url: source)
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 1920, height: 1080)
        generator.requestedTimeToleranceBefore = CMTime(seconds: 1, preferredTimescale: 600)
        generator.requestedTimeToleranceAfter = CMTime(seconds: 1, preferredTimescale: 600)
        let image = (try? generator.copyCGImage(at: CMTime(seconds: 0.5, preferredTimescale: 600), actualTime: nil))
            ?? (try? generator.copyCGImage(at: .zero, actualTime: nil))
        guard let image,
              let destination = CGImageDestinationCreateWithURL(url as CFURL, "public.jpeg" as CFString, 1, nil) else {
            return false
        }
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: 0.90] as CFDictionary)
        return CGImageDestinationFinalize(destination)
    }

    private nonisolated static func writePlaceholderPreview(to url: URL) -> Bool {
        guard let context = CGContext(data: nil, width: 32, height: 32, bitsPerComponent: 8,
                                      bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return false }
        context.setFillColor(red: 0.13, green: 0.16, blue: 0.21, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 32, height: 32))
        guard let image = context.makeImage(),
              let destination = CGImageDestinationCreateWithURL(url as CFURL, "public.jpeg" as CFString, 1, nil) else {
            return false
        }
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: 0.90] as CFDictionary)
        return CGImageDestinationFinalize(destination)
    }

    private func capturePreviews(for wallpaper: WEWallpaper, runtime: WallpaperRuntimeState,
                                 properties: [String: WEProjectProperty], fps: Int,
                                 displays: [DisplaySnapshot], loadFromMemory: Bool,
                                 directory: URL,
                                 webDeployment: ScreenSaverWebResources.Deployment? = nil) async -> [DisplaySnapshot] {
        guard (try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)) != nil else {
            return displays
        }
        let renderer = AppDelegate.shared.wallpaperViewModel.renderer
        return await withTaskGroup(of: DisplaySnapshot.self) { group in
            for display in displays {
                group.addTask { @MainActor in
                    var result = display
                    guard !Task.isCancelled else { return result }
                    let captureDisplayID = display.displayKey.flatMap {
                        DisplayRegistry.shared.displayID(for: DisplayKey(rawValue: $0))
                    } ?? display.displayID
                    if self.canReuseActiveRenderer(for: wallpaper, display: display, runtime: runtime, properties: properties) {
                        let url = directory.appendingPathComponent("display-\(display.displayID).heic")
                        let captured = await withCheckedContinuation { continuation in
                            renderer.snapshot(onDisplay: captureDisplayID, path: url.path) {
                                continuation.resume(returning: $0)
                            }
                        }
                        if captured { result.renderedPreviewSource = url; return result }
                    }
                    if wallpaper.kind == .web {
                        let url = directory.appendingPathComponent("display-\(display.displayID).png")
                        let rawProperties = display.runtime?.rawProperties.mapValues(\.foundationValue)
                            ?? WallpaperPropertyEncoding.values(properties)
                        let configuration = MirageWebWallpaperConfiguration(
                            renderDirectory: (webDeployment?.renderDirectory ?? wallpaper.renderDirectory).path,
                            entryPath: (webDeployment?.entryURL ?? wallpaper.resolvedEntryURL).path,
                            assetOverlayDirectories: (webDeployment?.overlays ?? wallpaper.assetOverlayDirectories).map(\.path),
                            rawProperties: MirageWebResourcePaths.remapProperties(rawProperties, using: webDeployment?.mappings ?? [:]),
                            colorAdjustment: display.runtime?.colorAdjustment ?? runtime.colorAdjustment,
                            fps: fps, loadFromMemory: loadFromMemory)
                        if await Self.captureWebPreview(configuration, displayID: captureDisplayID, to: url) {
                            result.renderedPreviewSource = url
                        }
                        return result
                    }
                    let url = directory.appendingPathComponent("display-\(display.displayID).heic")
                    var options = RenderOptions()
                    options.sceneBackend = AppDelegate.shared.globalSettingsViewModel.savedSettings.effectiveSceneBackend
                    options.fps = min(max(fps, 10), 60)
                    options.muted = true
                    options.fillMode = display.runtime.flatMap { FillMode(rawValue: $0.fillMode) } ?? runtime.fillMode
                    options.blurPortraitImages = display.runtime?.blurPortraitImages ?? runtime.blurPortraitImages
                    options.position = display.position
                    options.speed = display.runtime?.speed ?? runtime.speed
                    options.colorAdjustment = display.runtime?.colorAdjustment ?? runtime.colorAdjustment
                    options.scriptStorage = display.runtime?.scriptStorage
                    options.loadFromMemory = loadFromMemory
                    options.userProperties = display.runtime?.properties(for: wallpaper) ?? properties
                    let cancellation = MiragePreviewCancellation()
                    let captured = await withTaskCancellationHandler {
                        await withCheckedContinuation { continuation in
                            let token = renderer.snapshot(wallpaper: wallpaper, onDisplay: captureDisplayID,
                                                          options: options, path: url.path) {
                                continuation.resume(returning: $0)
                            }
                            cancellation.install { renderer.cancelPreview(token) }
                        }
                    } onCancel: {
                        cancellation.cancel()
                    }
                    if captured {
                        result.renderedPreviewSource = url
                    } else if !Task.isCancelled {
                        MirageLogService.shared.append("Preview capture failed: display=\(display.displayID), kind=\(wallpaper.kind.rawValue), wallpaper=\(wallpaper.id)",
                                                       source: "wallpaper-extension")
                    }
                    return result
                }
            }
            var results: [DisplaySnapshot] = []
            for await result in group { results.append(result) }
            return results
        }
    }

    private static func captureWebPreview(_ configuration: MirageWebWallpaperConfiguration,
                                          displayID: UInt32, to url: URL) async -> Bool {
        guard #available(macOS 26.0, *) else { return false }
        let screen = NSScreen.screens.first {
            ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value == displayID
        }
        let displayBounds = CGDisplayBounds(displayID)
        let size = screen?.frame.size ?? (displayBounds.isEmpty ? CGSize(width: 1280, height: 720) : displayBounds.size)
        let library = Bundle.main.bundleURL.appendingPathComponent("Contents/Frameworks/libMirageWebSaver.dylib")
        let scale = min(screen?.backingScaleFactor ?? 1, 4096 / max(size.width, size.height))
        return await MirageWebFrameSession.writePreview(configuration: configuration, libraryURL: library,
                                                         displayID: displayID, size: size, scale: scale, to: url)
    }

    private func commitConfiguration(_ prepared: PreparedConfiguration, in container: URL) throws {
        configurationLock.lock()
        defer { configurationLock.unlock() }
        try Self.commitConfiguration(prepared, configurationURL: container.appendingPathComponent(configurationName))
    }

    nonisolated static func commitConfiguration(_ prepared: PreparedConfiguration, configurationURL: URL) throws {
        do {
            try FileManager.default.createDirectory(at: prepared.root.deletingLastPathComponent(), withIntermediateDirectories: true)
            try FileManager.default.moveItem(at: prepared.stagingRoot, to: prepared.root)
            try prepared.data.write(to: configurationURL, options: .atomic)
        } catch {
            try? FileManager.default.removeItem(at: prepared.root)
            if Self.isSharedContainerPermissionError(error) {
                throw DynamicLockScreenError.fullDiskAccessRequired
            }
            throw error
        }
    }

    nonisolated static func prepareConfiguration(_ wallpaper: WEWallpaper,
                                                         runtime: WallpaperRuntimeState,
                                                         properties: [String: WEProjectProperty],
                                                         fps: Int,
                                                         displays: [DisplaySnapshot],
                                                         loadFromMemory: Bool,
                                                         container: URL,
                                                         using staged: WallpaperDeployment? = nil) throws -> PreparedConfiguration {
        guard wallpaper.isValid, !displays.isEmpty else { throw DynamicLockScreenError.noWallpaper }
        guard wallpaper.kind.supportsDynamicLockScreen else {
            throw DynamicLockScreenError.unsupportedWallpaper
        }
        try validateWebTrust(for: wallpaper)
        do {
            try FileManager.default.createDirectory(at: container, withIntermediateDirectories: true)
        } catch {
            if Self.isSharedContainerPermissionError(error) {
                throw DynamicLockScreenError.fullDiskAccessRequired
            }
            throw error
        }
        let deployment = try staged ?? deploy(wallpaper: wallpaper, in: container)
        let root = container.appendingPathComponent("DynamicLockScreen/Deployments", isDirectory: true)
            .appendingPathComponent(deployment.root.lastPathComponent, isDirectory: true)
        func deployedPath(_ path: String) -> String {
            guard path.hasPrefix(deployment.root.path + "/") else { return path }
            return root.path + path.dropFirst(deployment.root.path.count)
        }
        let webMappings = deployment.web?.mappings.mapValues(deployedPath)
        var keepDeployment = false
        defer {
            if !keepDeployment { try? FileManager.default.removeItem(at: deployment.root) }
        }
        let storedStorage = WallpaperRenderSnapshot.storedScriptStorage(for: wallpaper)
        let fallbackRuntime = WallpaperRenderSnapshot(runtime: runtime, properties: properties,
                                                       scriptStorage: storedStorage)
        let revision = UUID()
        let sceneBackend = wallpaper.kind == .scene ? GlobalSettings.savedSceneBackend : nil
        let configuration = DynamicLockScreenConfiguration(
            version: 2,
            enabled: true,
            displays: Dictionary(uniqueKeysWithValues: try displays.map { display in
                let snapshot = display.runtime ?? fallbackRuntime
                let rawProperties: [String: AnyCodableValue]
                if let webMappings {
                    rawProperties = remapWebProperties(snapshot.rawProperties, using: webMappings)
                } else {
                    rawProperties = try deployedProperties(snapshot.rawProperties, in: deployment.root, publishedRoot: root)
                }
                let displayID = display.displayID
                guard let source = display.renderedPreviewSource, let data = renderedPreviewData(source: source) else {
                    MirageLogService.shared.append("Initial preview is unavailable for display \(displayID)", source: "wallpaper-extension")
                    throw DynamicLockScreenError.previewUnavailable
                }
                let previewURL = renderedPreviewURL(displayID: displayID, data: data, in: deployment.root)
                try data.write(to: previewURL, options: .atomic)
                let fallbackSource = display.fallbackSource
                let fallbackURL = fallbackSource.flatMap {
                    try? deployDesktopFallback(source: $0, displayID: displayID, in: container,
                        directory: deployment.root.appendingPathComponent("desktop-fallbacks", isDirectory: true))
                }
                let systemFallbackSource = display.systemFallbackSource
                let systemFallbackURL: URL?
                if systemFallbackSource?.resolvingSymlinksInPath()
                    == fallbackSource?.resolvingSymlinksInPath() {
                    systemFallbackURL = fallbackURL
                } else {
                    systemFallbackURL = systemFallbackSource.flatMap {
                        try? deployDesktopFallback(source: $0, displayID: displayID, in: container,
                        directory: deployment.root.appendingPathComponent("desktop-fallbacks", isDirectory: true))
                    }
                }
                let record = DynamicLockScreenDisplayConfiguration(
                    displayID: displayID,
                    wallpaperID: wallpaper.id,
                    title: wallpaper.project.title,
                    kind: wallpaper.kind.rawValue,
                    renderDirectory: deployedPath(deployment.renderDirectory.path),
                    entryPath: deployedPath(deployment.entryURL.path),
                    previewPath: deployedPath(previewURL.path),
                    desktopFallbackPath: fallbackURL.map { deployedPath($0.path) },
                    systemFallbackPath: systemFallbackURL.map { deployedPath($0.path) },
                    rawProperties: rawProperties,
                    fps: min(max(fps, 10), 60),
                    fillMode: snapshot.fillMode,
                    followsDefaultFillMode: snapshot.followsDefaultFillMode,
                    blurPortraitImages: snapshot.blurPortraitImages,
                    position: display.position,
                    loadFromMemory: loadFromMemory,
                    sceneBackend: sceneBackend,
                    renderedPreviewPath: deployedPath(previewURL.path),
                    displayKey: display.displayKey,
                    speed: snapshot.speed,
                    colorAdjustment: snapshot.colorAdjustment,
                    scriptStorage: snapshot.scriptStorage ?? storedStorage,
                    runtimeRevision: revision,
                    renderedPreviewRevision: display.previewIsProvisional ? UUID() : revision,
                    assetOverlayDirectories: deployment.web?.overlays.map { deployedPath($0.path) },
                    webResourceMappings: webMappings, webTrusted: deployment.web == nil ? nil : true
                )
                return ("display-\(displayID)", record)
            }),
            configuredAt: ProcessInfo.processInfo.systemUptime,
            configurationSession: WallpaperRenderSnapshot.configurationSession
        )
        let data = try JSONEncoder().encode(configuration)
        keepDeployment = true
        return PreparedConfiguration(stagingRoot: deployment.root, root: root, sceneBackend: sceneBackend, data: data)
    }

    func updateRuntime(_ snapshot: WallpaperRenderSnapshot, wallpaper: WEWallpaper,
                       displayKey: String, displayID: UInt32) {
        guard let configurationURL else { return }
        let requestedAt = ProcessInfo.processInfo.systemUptime
        let lock = configurationLock
        configurationUpdates.submit(key: "runtime:\(displayKey)") { [weak self] in
            lock.lock()
            defer { lock.unlock() }
            do {
                if let configuration = try Self.updateRuntime(snapshot, wallpaper: wallpaper,
                    displayKey: displayKey, displayID: displayID, configurationURL: configurationURL,
                    requestedAt: requestedAt) {
                    Self.postConfigurationChanged()
                    Task { @MainActor [weak self] in
                        self?.refreshRuntimePreviews(wallpaper: wallpaper, configuration: configuration)
                    }
                }
            } catch {
                NSLog("[Mirage] Lock screen runtime update failed: %@", error.localizedDescription)
            }
        }
    }

    nonisolated static func updateRuntime(_ snapshot: WallpaperRenderSnapshot, wallpaper: WEWallpaper,
                                          displayKey: String, displayID: UInt32,
                                          configurationURL: URL,
                                          requestedAt: TimeInterval = ProcessInfo.processInfo.systemUptime) throws -> DynamicLockScreenConfiguration? {
        guard FileManager.default.fileExists(atPath: configurationURL.path) else { return nil }
        let data = try Data(contentsOf: configurationURL)
        var configuration = try JSONDecoder().decode(DynamicLockScreenConfiguration.self, from: data)
        guard configuration.configurationSession != WallpaperRenderSnapshot.configurationSession ||
            (configuration.configuredAt ?? 0) <= requestedAt else { return nil }
        guard let key = configuration.displays.first(where: {
            $0.value.wallpaperID == wallpaper.id &&
                ($0.value.displayKey == displayKey || ($0.value.displayKey == nil && $0.value.displayID == displayID))
        })?.key, var display = configuration.displays[key] else { return nil }
        guard supports(display) else { return nil }
        let root = URL(fileURLWithPath: display.renderDirectory).deletingLastPathComponent()
        let properties = display.kind == "web"
            ? remapWebProperties(snapshot.rawProperties, using: display.webResourceMappings ?? [:])
            : try deployedProperties(snapshot.rawProperties, in: root, publishedRoot: root)
        let storage = snapshot.scriptStorage ?? WallpaperRenderSnapshot.storedScriptStorage(for: wallpaper)
        guard properties != display.rawProperties || display.fillMode != snapshot.fillMode ||
            display.followsDefaultFillMode != snapshot.followsDefaultFillMode ||
            display.blurPortraitImages != snapshot.blurPortraitImages ||
            (display.position ?? .center) != snapshot.position || (display.speed ?? 1) != snapshot.speed ||
            (display.colorAdjustment ?? .init()) != (snapshot.colorAdjustment ?? .init()) ||
            display.scriptStorage != storage else { return nil }
        display.rawProperties = properties
        display.fillMode = snapshot.fillMode
        display.followsDefaultFillMode = snapshot.followsDefaultFillMode
        display.blurPortraitImages = snapshot.blurPortraitImages
        display.position = snapshot.position
        display.speed = snapshot.speed
        display.colorAdjustment = snapshot.colorAdjustment
        display.scriptStorage = storage
        display.displayKey = displayKey
        display.runtimeRevision = UUID()
        configuration.displays[key] = display
        try JSONEncoder().encode(configuration).write(to: configurationURL, options: .atomic)
        return configuration
    }

    private func refreshRuntimePreviews(wallpaper: WEWallpaper, configuration: DynamicLockScreenConfiguration) {
        guard isEnabled, configuration.enabled != false, configurationRequestID == nil,
              let display = configuration.displays.values.first(where: { $0.wallpaperID == wallpaper.id }),
              let configurationURL, let data = try? Data(contentsOf: configurationURL),
              let current = try? JSONDecoder().decode(DynamicLockScreenConfiguration.self, from: data),
              current.enabled != false else { return }
        let records = configuration.displays.values.filter { $0.wallpaperID == wallpaper.id }
        guard records.allSatisfy({ record in
            guard let active = current.displays["display-\(record.displayID)"] else { return false }
            return active.wallpaperID == record.wallpaperID && active.renderDirectory == record.renderDirectory
                && active.runtimeRevision == record.runtimeRevision
        }) else { return }
        let snapshots = records.map(Self.previewSnapshot)
        let root = URL(fileURLWithPath: display.renderDirectory).deletingLastPathComponent()
        let source: WEWallpaper
        if display.kind == "web" {
            guard let deployed = try? Self.deployedWallpaper(for: display) else { return }
            source = deployed
        } else {
            source = wallpaper
        }
        startPreviewUpdate(for: source, runtime: WallpaperRuntimeState(), properties: [:],
                           fps: display.fps, displays: snapshots, loadFromMemory: display.loadFromMemory ?? false,
                           deployment: root, configurationURL: configurationURL)
    }

    private nonisolated static func previewSnapshot(_ record: DynamicLockScreenDisplayConfiguration) -> DisplaySnapshot {
        var runtime = WallpaperRenderSnapshot(runtime: WallpaperRuntimeState(), properties: [:],
                                              scriptStorage: record.scriptStorage)
        runtime.rawProperties = record.rawProperties
        runtime.fillMode = record.fillMode
        runtime.followsDefaultFillMode = record.followsDefaultFillMode
        runtime.blurPortraitImages = record.blurPortraitImages
        runtime.position = record.position ?? .center
        runtime.speed = record.speed ?? 1
        runtime.colorAdjustment = record.colorAdjustment
        return DisplaySnapshot(displayID: record.displayID, fallbackSource: nil, systemFallbackSource: nil,
                               position: runtime.position, displayKey: record.displayKey, runtime: runtime,
                               runtimeRevision: record.runtimeRevision)
    }

    private func repairStoredPreviews() async throws {
        guard let configurationURL else { throw DynamicLockScreenError.appGroupUnavailable }
        let lock = configurationLock
        let migrated = try await withCheckedThrowingContinuation { continuation in
            previewQueue.async {
                lock.lock()
                defer { lock.unlock() }
                continuation.resume(with: Result { try Self.migrateStoredPreviews(configurationURL: configurationURL) })
            }
        }
        try Task.checkCancellation()
        if migrated { MirageLockBridge.post(MirageLockBridge.previewNotification) }
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("mirage-lock-preview-\(UUID().uuidString)", isDirectory: true)
        defer { previewQueue.async { try? FileManager.default.removeItem(at: directory) } }
        for attempt in 0..<3 {
            try Task.checkCancellation()
            let configuration = try JSONDecoder().decode(DynamicLockScreenConfiguration.self,
                                                         from: Data(contentsOf: configurationURL))
            guard configuration.enabled != false else { throw CancellationError() }
            let pending = await withCheckedContinuation { continuation in
                previewQueue.async {
                    continuation.resume(returning: configuration.displays.values.filter {
                        !Self.hasCurrentPreview($0)
                    }.sorted { $0.displayID < $1.displayID })
                }
            }
            if pending.isEmpty { return }
            for record in pending {
                try Task.checkCancellation()
                let wallpaper = try await withCheckedThrowingContinuation { continuation in
                    previewQueue.async {
                        continuation.resume(with: Result { try Self.deployedWallpaper(for: record) })
                    }
                }
                let captured = await capturePreviews(for: wallpaper, runtime: WallpaperRuntimeState(), properties: [:],
                    fps: record.fps, displays: [Self.previewSnapshot(record)], loadFromMemory: record.loadFromMemory ?? false,
                    directory: directory)
                try Task.checkCancellation()
                let updated = try await publishCapturedPreviews(captured,
                    deployment: URL(fileURLWithPath: record.renderDirectory).deletingLastPathComponent(),
                    configurationURL: configurationURL, wallpaperID: record.wallpaperID,
                    fillMode: FillMode(rawValue: record.fillMode) ?? .cover)
                if updated { MirageLockBridge.post(MirageLockBridge.previewNotification) }
            }
            if attempt < 2 { try await Task.sleep(for: .milliseconds(250)) }
        }
        let configuration = try JSONDecoder().decode(DynamicLockScreenConfiguration.self,
                                                     from: Data(contentsOf: configurationURL))
        guard configuration.displays.values.allSatisfy(Self.hasCurrentPreview) else {
            throw DynamicLockScreenError.previewUnavailable
        }
    }

    nonisolated static func migrateStoredPreviews(configurationURL: URL) throws -> Bool {
        let configuration = try JSONDecoder().decode(DynamicLockScreenConfiguration.self,
                                                     from: Data(contentsOf: configurationURL))
        guard configuration.enabled != false else { return false }
        var updated = false
        for record in configuration.displays.values {
            guard record.renderedPreviewRevision == record.runtimeRevision,
                  !hasCurrentPreview(record), let path = record.renderedPreviewPath,
                  let image = renderedPreviewData(source: URL(fileURLWithPath: path)) else { continue }
            let published = try publishPreviews([(previewSnapshot(record), image)],
                deployment: URL(fileURLWithPath: record.renderDirectory).deletingLastPathComponent(),
                configurationURL: configurationURL, wallpaperID: record.wallpaperID,
                fillMode: FillMode(rawValue: record.fillMode) ?? .cover)
            updated = updated || published
        }
        return updated
    }

    nonisolated static func hasCurrentPreview(_ display: DynamicLockScreenDisplayConfiguration) -> Bool {
        guard display.renderedPreviewRevision == display.runtimeRevision,
              let path = display.renderedPreviewPath,
              let data = try? Data(contentsOf: URL(fileURLWithPath: path)),
              let source = CGImageSourceCreateWithData(data as CFData, nil),
              CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceThumbnailMaxPixelSize: 1
              ] as CFDictionary) != nil else { return false }
        let root = URL(fileURLWithPath: display.renderDirectory).deletingLastPathComponent()
        return URL(fileURLWithPath: path).standardizedFileURL
            == renderedPreviewURL(displayID: display.displayID, data: data, in: root).standardizedFileURL
    }

    nonisolated static func deployedWallpaper(for record: DynamicLockScreenDisplayConfiguration) throws -> WEWallpaper {
        let root = URL(fileURLWithPath: record.renderDirectory).standardizedFileURL.resolvingSymlinksInPath()
        let entry = URL(fileURLWithPath: record.entryPath).standardizedFileURL.resolvingSymlinksInPath()
        guard entry.path.hasPrefix(root.path + "/"), FileManager.default.isReadableFile(atPath: entry.path),
              supports(record) else {
            throw DynamicLockScreenError.unsupportedWallpaper
        }
        let properties = record.rawProperties.mapValues { value -> [String: Any] in
            switch value {
            case .object(let descriptor):
                var result = descriptor.mapValues(\.foundationValue)
                if let icon = result["icon"] { result["_mirageShortcutIcon"] = icon }
                return result
            case .bool: return ["type": "bool", "value": value.foundationValue]
            case .number: return ["type": "slider", "value": value.foundationValue]
            default: return ["type": "text", "value": value.foundationValue]
            }
        }
        let data = try JSONSerialization.data(withJSONObject: [
            "file": String(entry.path.dropFirst(root.path.count + 1)), "preview": "",
            "title": record.title, "type": record.kind, "general": ["properties": properties]
        ])
        let project = try JSONDecoder().decode(WEProject.self, from: data)
        if record.kind == "video" {
            try data.write(to: root.appendingPathComponent("project.json"), options: .atomic)
        }
        return WEWallpaper(using: project, where: URL(fileURLWithPath: record.wallpaperID), renderDirectory: root,
                           assetOverlayDirectories: (record.assetOverlayDirectories ?? []).map { URL(fileURLWithPath: $0) })
    }

    private func reportPreviewFailure(_ error: Error) {
        previewFailure = L("动态锁屏预览生成失败，请重试；详细原因已写入日志")
        registrationErrorMessage = previewFailure
        connectionState = .failed
        MirageLogService.shared.append("Lock screen preview: \(error.localizedDescription)", source: "wallpaper-extension")
    }

    private func resumePreviewRecoveryIfNeeded() {
        guard previewRecoveryPending, canUse, restorationTask == nil,
              previewTask == nil, configurationRequestID == nil else { return }
        previewRecoveryPending = false
        if previewFailure != nil { restoreConfigurationAndRegister() }
    }

    func updatePosition(_ position: WallpaperPosition, fillMode: FillMode,
                        wallpaperID: String, displayID: UInt32) {
        guard let configurationURL else { return }
        let lock = configurationLock
        configurationUpdates.submit(key: "position:\(displayID)") { [weak self] in
            lock.lock()
            defer { lock.unlock() }
            guard let data = try? Data(contentsOf: configurationURL),
                  var configuration = try? JSONDecoder().decode(DynamicLockScreenConfiguration.self, from: data),
                  let key = configuration.displays.first(where: {
                      $0.value.displayID == displayID && $0.value.wallpaperID == wallpaperID
                  })?.key,
                  var display = configuration.displays[key],
                  (display.position ?? .center) != position || display.fillMode != fillMode.rawValue else { return }
            display.position = position
            display.fillMode = fillMode.rawValue
            display.runtimeRevision = UUID()
            configuration.displays[key] = display
            guard let updated = try? JSONEncoder().encode(configuration),
                  (try? updated.write(to: configurationURL, options: .atomic)) != nil else { return }
            Self.postConfigurationChanged()
            Task { @MainActor [weak self] in
                guard let self, self.canUse, self.configurationRequestID == nil else { return }
                do {
                    let wallpaper = try Self.deployedWallpaper(for: display)
                    self.refreshRuntimePreviews(wallpaper: wallpaper, configuration: configuration)
                } catch {
                    self.reportPreviewFailure(error)
                }
            }
        }
    }

    func updateGlobalSettings(loadFromMemory enabled: Bool, defaultMode: FillMode,
                              blurPortraitImages: Bool, sceneBackend: SceneBackend) {
        guard let configurationURL else { return }
        let lock = configurationLock
        configurationUpdates.submit(key: "loadFromMemory") { [weak self] in
            lock.lock()
            defer { lock.unlock() }
            guard let data = try? Data(contentsOf: configurationURL),
                  var configuration = try? JSONDecoder().decode(DynamicLockScreenConfiguration.self, from: data)
            else { return }
            var changed = [DynamicLockScreenDisplayConfiguration]()
            for (key, var record) in configuration.displays {
                record.loadFromMemory = enabled
                if record.kind == "scene", (record.sceneBackend ?? .vulkan) != sceneBackend {
                    record.sceneBackend = sceneBackend
                    record.runtimeRevision = UUID()
                    changed.append(record)
                }
                if record.kind == "image" || record.kind == "video" {
                    let mode = record.followsDefaultFillMode == true ? defaultMode.rawValue : record.fillMode
                    let blur = record.kind == "image" && blurPortraitImages
                    if record.fillMode != mode || (record.blurPortraitImages ?? false) != blur {
                        record.fillMode = mode
                        record.blurPortraitImages = blur
                        record.runtimeRevision = UUID()
                        changed.append(record)
                    }
                }
                configuration.displays[key] = record
            }
            guard let updated = try? JSONEncoder().encode(configuration),
                  (try? updated.write(to: configurationURL, options: .atomic)) != nil else { return }
            Self.postConfigurationChanged()
            guard let record = changed.first else { return }
            Task { @MainActor [weak self, configuration] in
                guard let self, self.canUse, self.configurationRequestID == nil else { return }
                do {
                    let wallpaper = try Self.deployedWallpaper(for: record)
                    self.refreshRuntimePreviews(wallpaper: wallpaper, configuration: configuration)
                } catch {
                    self.reportPreviewFailure(error)
                }
            }
        }
    }

    func flushConfigurationUpdates() {
        configurationUpdates.flush()
    }

    func refreshDesktopFallback(forDisplay displayID: UInt32) {
        guard let source = DesktopOverrideService.shared.dynamicLockScreenFallbackURL(
            forDisplay: displayID)
        else { return }
        _ = try? updateDesktopFallback(from: source, forDisplay: displayID)
    }

    func refreshDesktopFallbacks() {
        guard let configurationURL,
              let data = try? Data(contentsOf: configurationURL),
              let configuration = try? JSONDecoder().decode(DynamicLockScreenConfiguration.self, from: data)
        else { return }
        configuration.displays.values.forEach { refreshDesktopFallback(forDisplay: $0.displayID) }
    }

    @discardableResult
    func updateDesktopFallback(from source: URL, forDisplay displayID: UInt32) throws -> Bool {
        configurationLock.lock()
        defer { configurationLock.unlock() }
        guard let configurationURL,
              let data = try? Data(contentsOf: configurationURL),
              var configuration = try? JSONDecoder().decode(
                DynamicLockScreenConfiguration.self, from: data),
              var record = configuration.displays["display-\(displayID)"],
              let container = sharedContainerURL else { return false }
        let fallback = try Self.deployDesktopFallback(
            source: source, displayID: displayID, in: container)
        record.desktopFallbackPath = fallback.path
        configuration.displays["display-\(displayID)"] = record
        do {
            let updated = try JSONEncoder().encode(configuration)
            try updated.write(to: configurationURL, options: .atomic)
        } catch {
            try? FileManager.default.removeItem(at: fallback)
            throw error
        }
        notifyDesktopFallbackChanged()
        cleanupDesktopFallbacks()
        return true
    }

    func restoreSystemDesktopFallbacks() {
        configurationLock.lock()
        defer { configurationLock.unlock() }
        guard let configurationURL,
              let data = try? Data(contentsOf: configurationURL),
              var configuration = try? JSONDecoder().decode(
                DynamicLockScreenConfiguration.self, from: data)
        else { return }
        var changed = false
        for key in configuration.displays.keys {
            guard var record = configuration.displays[key] else { continue }
            if let path = record.systemFallbackPath,
               FileManager.default.fileExists(atPath: path) {
                if record.desktopFallbackPath != path {
                    record.desktopFallbackPath = path
                    configuration.displays[key] = record
                    changed = true
                }
                continue
            }
            guard let container = sharedContainerURL,
                  let source = DesktopOverrideService.shared.dynamicLockScreenSystemFallbackURL(
                    forDisplay: record.displayID),
                  let fallback = try? Self.deployDesktopFallback(
                    source: source, displayID: record.displayID, in: container)
            else { continue }
            record.desktopFallbackPath = fallback.path
            record.systemFallbackPath = fallback.path
            configuration.displays[key] = record
            changed = true
        }
        guard changed,
              let updated = try? JSONEncoder().encode(configuration),
              (try? updated.write(to: configurationURL, options: .atomic)) != nil
        else { return }
        notifyDesktopFallbackChanged()
        cleanupDesktopFallbacks()
    }

    func clearConfiguration() {
        previewTask?.cancel()
        previewTask = nil
        previewRequestID = nil
        restorationTask?.cancel()
        restorationTask = nil
        restorationRequestID = nil
        previewFailure = nil
        previewRecoveryPending = false
        cleanedPreviewDigest = nil
        configurationRequestID = nil
        registrationErrorMessage = nil
        if !isEnabled { connectionState = .disabled }
        configurationLock.lock()
        defer { configurationLock.unlock() }
        restoreSystemDesktopFallbacks()
        do {
            guard let configurationURL else { return }
            let data = try Data(contentsOf: configurationURL)
            var configuration = try JSONDecoder().decode(DynamicLockScreenConfiguration.self, from: data)
            configuration.enabled = false
            try JSONEncoder().encode(configuration).write(to: configurationURL, options: .atomic)
        } catch {
            if (error as NSError).domain == NSCocoaErrorDomain,
               (error as NSError).code == NSFileReadNoSuchFileError { return }
            registrationErrorMessage = L("无法保存动态锁屏状态") + ": " + error.localizedDescription
            connectionState = .failed
        }
        notifyConfigurationChanged()
    }

    func revokeWebLockScreen() {
        configurationLock.lock()
        defer { configurationLock.unlock() }
        guard let configurationURL, let data = try? Data(contentsOf: configurationURL),
              let current = try? JSONDecoder().decode(DynamicLockScreenConfiguration.self, from: data),
              current.displays.values.contains(where: { $0.kind == "web" }) else { return }
        clearConfiguration()
        if isEnabled && connectionState != .failed { connectionState = .needsWallpaper }
    }

    func openSystemSettings() {
        if canUse, isConfigured {
            restoreConfigurationAndRegister(requireAcknowledgement: true)
        }
        showSystemSettings()
    }

    private func showSystemSettings() {
        guard let url = URL(string: "x-apple.systempreferences:com.apple.Wallpaper-Settings.extension") else { return }
        NSWorkspace.shared.open(url)
    }

    func openFullDiskAccessSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles"),
           NSWorkspace.shared.open(url) {
            return
        }
        NSWorkspace.shared.open(URL(fileURLWithPath: "/System/Applications/System Settings.app"))
    }

    private var sharedContainerURL: URL? {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroupID)
    }

    private nonisolated static func playableEntryURL(for wallpaper: WEWallpaper) -> URL {
        let source = wallpaper.resolvedEntryURL.resolvingSymlinksInPath()
        guard wallpaper.kind == .video else { return source }
        let digest = SHA256.hash(data: Data(source.path.utf8)).map { String(format: "%02x", $0) }.joined()
        let cache = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Mirage/VideoCache", isDirectory: true)
            .appendingPathComponent("\(digest).mp4")
        return FileManager.default.fileExists(atPath: cache.path) ? cache : source
    }

    private nonisolated static func deploy(wallpaper: WEWallpaper, in container: URL) throws -> WallpaperDeployment {
        let deployments = container.appendingPathComponent("DynamicLockScreen/Staging", isDirectory: true)
        let root = deployments.appendingPathComponent(UUID().uuidString.lowercased(), isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: deployments, withIntermediateDirectories: true)
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        } catch {
            if Self.isSharedContainerPermissionError(error) {
                throw DynamicLockScreenError.fullDiskAccessRequired
            }
            throw error
        }

        let source = playableEntryURL(for: wallpaper)
        let renderDirectory = root.appendingPathComponent("render", isDirectory: true)
        do {
            if wallpaper.kind == .web {
                let web = try ScreenSaverWebResources.deploy(wallpaper, to: root)
                return WallpaperDeployment(root: root, renderDirectory: web.renderDirectory, entryURL: web.entryURL, web: web)
            }
            let entryURL: URL
            if wallpaper.kind == .scene {
                let sourceRoot = wallpaper.renderDirectory.resolvingSymlinksInPath()
                try FileManager.default.copyItem(at: sourceRoot, to: renderDirectory)
                let relativeEntry = source.path.hasPrefix(sourceRoot.path + "/")
                    ? String(source.path.dropFirst(sourceRoot.path.count + 1))
                    : source.lastPathComponent
                entryURL = renderDirectory.appendingPathComponent(relativeEntry)
                if !FileManager.default.fileExists(atPath: entryURL.path) {
                    try FileManager.default.createDirectory(at: entryURL.deletingLastPathComponent(), withIntermediateDirectories: true)
                    try linkOrCopy(source, to: entryURL)
                }
            } else {
                try FileManager.default.createDirectory(at: renderDirectory, withIntermediateDirectories: true)
                entryURL = renderDirectory.appendingPathComponent(source.lastPathComponent)
                try linkOrCopy(source, to: entryURL)
            }
            return WallpaperDeployment(root: root, renderDirectory: renderDirectory, entryURL: entryURL)
        } catch {
            try? FileManager.default.removeItem(at: root)
            throw error
        }
    }

    private nonisolated static func supports(_ record: DynamicLockScreenDisplayConfiguration) -> Bool {
        let kind = WallpaperKind(rawType: record.kind)
        return kind.supportsDynamicLockScreen && (kind != .web ||
            (record.webTrusted == true && WallpaperViewModel.isWallpaperPersistentlyTrusted(atPath: record.wallpaperID)))
    }

    private nonisolated static func validateWebTrust(for wallpaper: WEWallpaper) throws {
        guard wallpaper.kind != .web || WallpaperViewModel.isWallpaperPersistentlyTrusted(atPath: wallpaper.id) else {
            throw DynamicLockScreenError.untrustedWebWallpaper
        }
    }

    private nonisolated static func remapWebProperties(_ properties: [String: AnyCodableValue],
                                                      using mappings: [String: String]) -> [String: AnyCodableValue] {
        MirageWebResourcePaths.remapProperties(properties.mapValues(\.foundationValue), using: mappings)
            .mapValues(AnyCodableValue.init)
    }

    private nonisolated static func deployedProperties(_ properties: [String: AnyCodableValue],
                                                        in root: URL, publishedRoot: URL) throws -> [String: AnyCodableValue] {
        var result = properties
        for (key, value) in properties {
            guard case .object(var descriptor) = value,
                  case .string(let type) = descriptor["type"] else { continue }
            let field: String
            switch type {
            case "scenetexture": field = "value"
            case "usershortcut": field = "icon"
            default: continue
            }
            guard case .string(let path) = descriptor[field] else { continue }
            let deployed = try deployPropertyAsset(path, key: key, in: root)
            let published = deployed.hasPrefix(root.path + "/")
                ? publishedRoot.path + deployed.dropFirst(root.path.count) : deployed
            descriptor[field] = .string(published)
            result[key] = .object(descriptor)
        }
        return result
    }

    private nonisolated static func deployPropertyAsset(_ path: String, key: String, in root: URL) throws -> String {
        guard !path.isEmpty, (path as NSString).isAbsolutePath else { return path }
        let source = URL(fileURLWithPath: path).resolvingSymlinksInPath()
        guard FileManager.default.fileExists(atPath: source.path) else {
            if path.hasPrefix("/assets/") || path.hasPrefix("/cache/") { return path }
            throw CocoaError(.fileReadNoSuchFile)
        }
        let attributes = try source.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey])
        let identity = "\(key)|\(source.path)|\(attributes.contentModificationDate?.timeIntervalSince1970 ?? 0)|\(attributes.fileSize ?? 0)"
        let digest = SHA256.hash(data: Data(identity.utf8))
            .map { String(format: "%02x", $0) }.joined()
        let directory = root.appendingPathComponent("property-assets/\(digest)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let destination = directory.appendingPathComponent(source.lastPathComponent, isDirectory: source.hasDirectoryPath)
        if !FileManager.default.fileExists(atPath: destination.path) {
            try FileManager.default.copyItem(at: source, to: destination)
        }
        return destination.path
    }

    private nonisolated static func renderedPreviewURL(displayID: UInt32, data: Data, in root: URL) -> URL {
        let ext = data.starts(with: [0x89, 0x50, 0x4E, 0x47]) ? "png" : "jpg"
        return root.appendingPathComponent("rendered-preview-\(displayID)-\(MirageLockBridge.digest(data)).\(ext)")
    }

    private nonisolated static func renderedPreviewData(source url: URL) -> Data? {
        guard (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true,
              let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let maxSize = 2560
        if let type = CGImageSourceGetType(source) as String?, type == "public.jpeg",
           let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
           let width = properties[kCGImagePropertyPixelWidth] as? Int,
           let height = properties[kCGImagePropertyPixelHeight] as? Int,
           width > 0, height > 0, max(width, height) <= maxSize,
           (properties[kCGImagePropertyOrientation] as? Int ?? 1) == 1,
           let raw = try? Data(contentsOf: url) {
            return raw
        }
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxSize
        ] as CFDictionary) else { return nil }
        let data = NSMutableData()
        guard let encoder = CGImageDestinationCreateWithData(data, "public.jpeg" as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(encoder, image, [
            kCGImageDestinationLossyCompressionQuality: 0.90
        ] as CFDictionary)
        guard CGImageDestinationFinalize(encoder) else { return nil }
        return data as Data
    }

    private nonisolated static func deployDesktopFallback(source: URL, displayID: UInt32, in container: URL, directory: URL? = nil) throws -> URL {
        let source = source.resolvingSymlinksInPath()
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: source.path, isDirectory: &isDirectory),
              !isDirectory.boolValue else {
            throw CocoaError(.fileReadNoSuchFile)
        }
        let directory = directory ?? container.appendingPathComponent("DynamicLockScreen/DesktopFallbacks", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let extensionName = source.pathExtension.isEmpty ? "png" : source.pathExtension
        let destination = directory.appendingPathComponent(
            "display-\(displayID)-\(UUID().uuidString.lowercased()).\(extensionName)")
        try FileManager.default.copyItem(at: source, to: destination)
        return destination
    }

    private nonisolated static func linkOrCopy(_ source: URL, to destination: URL) throws {
        do {
            try FileManager.default.linkItem(at: source, to: destination)
        } catch {
            try FileManager.default.copyItem(at: source, to: destination)
        }
    }

    private nonisolated static func isSharedContainerPermissionError(_ error: Error) -> Bool {
        let nsError = error as NSError
        if nsError.domain == NSCocoaErrorDomain,
           nsError.code == CocoaError.fileReadNoPermission.rawValue
            || nsError.code == CocoaError.fileWriteNoPermission.rawValue {
            return true
        }
        if nsError.domain == NSPOSIXErrorDomain,
           nsError.code == Int(EACCES) || nsError.code == Int(EPERM) {
            return true
        }
        if let underlying = nsError.userInfo[NSUnderlyingErrorKey] as? Error {
            return isSharedContainerPermissionError(underlying)
        }
        return false
    }

    private func cleanupDeployments(except active: URL) {
        let directory = active.deletingLastPathComponent()
        let configurationURL = configurationURL
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 30) {
            guard let entries = try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) else { return }
            guard let configurationURL,
                  let data = try? Data(contentsOf: configurationURL),
                  let configuration = try? JSONDecoder().decode(DynamicLockScreenConfiguration.self, from: data) else {
                return
            }
            let configuredRoots = Set(configuration.displays.values.map {
                URL(fileURLWithPath: $0.renderDirectory).deletingLastPathComponent().standardizedFileURL.path
            })
            let activePath = active.standardizedFileURL.path
            let cutoff = Date().addingTimeInterval(-30)
            for entry in entries {
                let entryPath = entry.standardizedFileURL.path
                guard entryPath != activePath, !configuredRoots.contains(entryPath) else { continue }
                let modified = (try? entry.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
                guard modified.map({ $0 < cutoff }) ?? true else { continue }
                try? FileManager.default.removeItem(at: entry)
            }
        }
    }

    private func cleanupDesktopFallbacks() {
        guard let container = sharedContainerURL else { return }
        let directory = container.appendingPathComponent("DynamicLockScreen/DesktopFallbacks", isDirectory: true)
        let configurationURL = configurationURL
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 30) {
            guard let entries = try? FileManager.default.contentsOfDirectory(
                at: directory, includingPropertiesForKeys: nil, options: .skipsHiddenFiles
            ), let configurationURL,
                  let data = try? Data(contentsOf: configurationURL),
                  let configuration = try? JSONDecoder().decode(
                    DynamicLockScreenConfiguration.self, from: data)
            else { return }
            let keep = Set(configuration.displays.values.compactMap(\.desktopFallbackPath).map {
                URL(fileURLWithPath: $0).standardizedFileURL.path
            }).union(configuration.displays.values.compactMap(\.systemFallbackPath).map {
                URL(fileURLWithPath: $0).standardizedFileURL.path
            })
            for entry in entries where !keep.contains(entry.standardizedFileURL.path) {
                try? FileManager.default.removeItem(at: entry)
            }
        }
    }

    private func registerExtension(forceRestart: Bool = false, forceRegistration: Bool = false,
                                   requireAcknowledgement: Bool = false) {
        guard canUse, let container = sharedContainerURL else { return }
        let appURL = Bundle.main.bundleURL
        let extensionURL = appURL.appendingPathComponent("Contents/Extensions/MirageWallpaperExtension.appex")
        let requests = extensionRequests
        let requestID = requests.begin()
        let previousFingerprint = UserDefaults.standard.string(forKey: registeredExtensionFingerprintKey)
        let needsAcknowledgement = requireAcknowledgement || requiresSettingsAcknowledgement
        requiresSettingsAcknowledgement = needsAcknowledgement
        activeProbe = nil
        connectionState = .preparing
        registrationErrorMessage = nil
        let initialTimeout: TimeInterval = (!forceRestart && !forceRegistration && ProcessInfo.processInfo.systemUptime < 120) ? 25 : 8
        wallpaperServices.register { [weak self] liveSystem, pendingRestart in
            guard requests.isCurrent(requestID) else { return }
            let log: (String) -> Void = { MirageLogService.shared.append($0, source: "wallpaper-extension") }
            var system = liveSystem
            system.log = log
            system.run = { WallpaperExtensionController.runTool($0, arguments: $1, log: log) }
            let result = Result {
                try WallpaperExtensionController.register(
                    appURL: appURL, extensionURL: extensionURL, container: container,
                    previousFingerprint: previousFingerprint, forceRestart: forceRestart || pendingRestart,
                    forceRegistration: forceRegistration, requireAcknowledgement: needsAcknowledgement,
                    initialAcknowledgementTimeout: initialTimeout,
                    system: system,
                    isCurrent: { requests.isCurrent(requestID) })
            }
            Task { @MainActor [weak self] in
                guard let self, self.canUse, requests.isCurrent(requestID) else { return }
                self.requiresSettingsAcknowledgement = false
                switch result {
                case .success(let registration):
                    self.activeProbe = (registration.probe, registration.identity, container)
                    switch registration.outcome {
                    case .awaitingSystemSettings:
                        UserDefaults.standard.set(registration.fingerprint, forKey: self.registeredExtensionFingerprintKey)
                        self.connectionState = .awaitingSystemSettings
                    case .acknowledged(let report):
                        UserDefaults.standard.set(registration.fingerprint, forKey: self.registeredExtensionFingerprintKey)
                        self.applyConnectionReport(report, selection: registration.selection)
                    case .failed(let failure):
                        self.applyRegistrationFailure(failure)
                    }
                    self.refreshConnectionStatus()
                case .failure(let error):
                    self.applyRegistrationFailure(.wrapping(error))
                }
            }
        }
    }

    private func applyRegistrationFailure(_ failure: WallpaperExtensionController.Failure) {
        if failure.reason != .connectionFailed { activeProbe = nil }
        connectionState = .failed
        switch failure.reason {
        case .notFound:
            registrationErrorMessage = L("系统尚未发现动态锁屏扩展，请稍后重试；详细原因已写入日志")
        case .unreadableResponse:
            registrationErrorMessage = L("无法读取系统返回的动态锁屏扩展信息；详细原因已写入日志")
        case .conflictingCopies:
            registrationErrorMessage = L("系统返回了其他位置的 Mirage 扩展。请退出其他副本，移除不再使用的 Mirage 副本后重试。扩展位置：%@",
                                         failure.conflictingPaths.joined(separator: "\n"))
        case .notEnabled:
            registrationErrorMessage = L("动态锁屏扩展尚未启用，请检查系统扩展设置后重试；详细原因已写入日志")
        case .unexpectedResults:
            registrationErrorMessage = L("系统返回的动态锁屏扩展记录异常；详细原因已写入日志")
        case .commandFailed:
            registrationErrorMessage = L("动态锁屏扩展注册命令执行失败；详细原因已写入日志")
        case .runtimeMismatch:
            registrationErrorMessage = L("系统载入的动态锁屏扩展与当前版本不匹配。请检查是否有其他 Mirage 副本，然后重试。扩展位置：%@",
                                         failure.conflictingPaths.joined(separator: "\n"))
        case .connectionFailed:
            registrationErrorMessage = L("动态锁屏恢复失败，请重试；详细原因已写入日志")
        }
        MirageLogService.shared.append("reason=\(failure.reason) macOS=\(ProcessInfo.processInfo.operatingSystemVersionString)\n\(failure.diagnostics)",
                                       source: "wallpaper-extension")
    }

    func retryConnection() {
        if isEnabled {
            restoreConfigurationAndRegister(forceRestart: true, forceRegistration: true, requireAcknowledgement: true)
            showSystemSettings()
        } else {
            clearConfiguration()
        }
    }

    private func applyConnectionReport(_ report: MirageLockReport,
                                       selection: WallpaperExtensionController.SelectionState) {
        cleanupAcknowledgedPreviews(report)
        if let previewFailure {
            connectionState = .failed
            registrationErrorMessage = previewFailure
            return
        }
        registrationErrorMessage = nil
        if selection == .notSelected {
            connectionState = .awaitingSelection
        } else {
            connectionState = report.readyDisplayIDs.isEmpty ? .connected : .ready
        }
    }

    private func cleanupAcknowledgedPreviews(_ report: MirageLockReport) {
        guard report.settingsReady, report.error == nil,
              let digest = report.configurationDigest, cleanedPreviewDigest != digest,
              let configurationURL else { return }
        cleanedPreviewDigest = digest
        let lock = configurationLock
        previewQueue.async { [weak self] in
            lock.lock()
            defer { lock.unlock() }
            guard let data = try? Data(contentsOf: configurationURL), MirageLockBridge.digest(data) == digest,
                  let configuration = try? JSONDecoder().decode(DynamicLockScreenConfiguration.self, from: data) else { return }
            let roots = Set(configuration.displays.values.map {
                URL(fileURLWithPath: $0.renderDirectory).deletingLastPathComponent()
            })
            for root in roots { Self.cleanupPreviews(in: root, configuration: configuration) }
            if let root = roots.first {
                Task { @MainActor [weak self] in self?.cleanupDeployments(except: root) }
            }
        }
    }

    private func refreshConnectionStatus() {
        guard canUse, let active = activeProbe else { return }
        statusUpdates.submit(key: "status") { [weak self] in
            let reports = WallpaperExtensionController.runningReports(
                probe: active.probe, identifier: active.identity.identifier, container: active.container)
            let selection = WallpaperExtensionController.selectionState(
                identifier: active.identity.identifier)
            let health: WallpaperExtensionController.Health
            do {
                let data = try Data(contentsOf: active.container.appendingPathComponent(MirageLockBridge.configurationName))
                health = WallpaperExtensionController.connectionHealth(
                    reports: reports, probe: active.probe, identity: active.identity,
                    configurationDigest: MirageLockBridge.digest(data))
            } catch {
                health = .init(errorMessage: error.localizedDescription)
            }
            Task { @MainActor [weak self] in
                guard let self, self.canUse, self.activeProbe?.probe.id == active.probe.id else { return }
                if let mismatch = health.mismatch {
                    let now = ProcessInfo.processInfo.systemUptime
                    if let last = self.lastMismatchRecovery,
                       now - last < WallpaperExtensionController.restartAcknowledgementTimeout {
                        self.applyRegistrationFailure(mismatch)
                        return
                    }
                    self.lastMismatchRecovery = now
                    MirageLogService.shared.append(mismatch.diagnostics, source: "wallpaper-extension")
                    self.registerExtension(forceRestart: true, forceRegistration: true)
                } else if let error = health.errorMessage {
                    self.connectionState = .failed
                    self.registrationErrorMessage = L("动态锁屏恢复失败，请重试；详细原因已写入日志")
                    MirageLogService.shared.append(error, source: "wallpaper-extension")
                } else {
                    guard let report = health.report else {
                        if self.registrationErrorMessage == nil { self.connectionState = .awaitingSystemSettings }
                        return
                    }
                    UserDefaults.standard.set(active.identity.fingerprint, forKey: self.registeredExtensionFingerprintKey)
                    self.applyConnectionReport(report, selection: selection)
                }
            }
        }
    }

    private func restoreConfigurationAndRegister(forceRestart: Bool = false, forceRegistration: Bool = false,
                                                  requireAcknowledgement: Bool = false) {
        guard configurationRequestID == nil else { return }
        restorationTask?.cancel()
        let requestID = UUID()
        restorationRequestID = requestID
        extensionRequests.cancel()
        activeProbe = nil
        registrationErrorMessage = nil
        connectionState = .preparing
        restorationTask = Task { @MainActor [weak self] in
            guard let self else { return }
            defer {
                if restorationRequestID == requestID {
                    restorationRequestID = nil
                    restorationTask = nil
                    resumePreviewRecoveryIfNeeded()
                }
                if restorationTask == nil { wallpaperServices.finishLaunch() }
            }
            guard !Task.isCancelled, restorationRequestID == requestID else { return }
            guard canUse else {
                applyRegistrationFailure(.wrapping(DynamicLockScreenError.appGroupUnavailable))
                return
            }
            var repairingPreviews = false
            do {
                guard try activateStoredConfiguration() else {
                    requiresSettingsAcknowledgement = false
                    connectionState = .needsWallpaper
                    return
                }
                repairingPreviews = true
                try await repairStoredPreviews()
                guard !Task.isCancelled, canUse, restorationRequestID == requestID else { return }
                previewFailure = nil
                notifyConfigurationChanged()
                registerExtension(forceRestart: forceRestart, forceRegistration: forceRegistration,
                                  requireAcknowledgement: requireAcknowledgement)
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled, restorationRequestID == requestID else { return }
                requiresSettingsAcknowledgement = false
                if repairingPreviews {
                    reportPreviewFailure(error)
                } else {
                    previewFailure = nil
                    connectionState = .failed
                    registrationErrorMessage = L("动态锁屏配置无法读取，请检查文件访问权限或重新设置壁纸")
                    MirageLogService.shared.append(error.localizedDescription, source: "wallpaper-extension")
                }
            }
        }
    }

    private func activateStoredConfiguration() throws -> Bool {
        configurationLock.lock()
        defer { configurationLock.unlock() }
        guard let configurationURL else { throw DynamicLockScreenError.appGroupUnavailable }
        let data: Data
        do {
            data = try Data(contentsOf: configurationURL)
        } catch {
            if (error as NSError).domain == NSCocoaErrorDomain,
               (error as NSError).code == NSFileReadNoSuchFileError { return false }
            throw error
        }
        var configuration = try JSONDecoder().decode(DynamicLockScreenConfiguration.self, from: data)
        guard (1...2).contains(configuration.version), !configuration.displays.isEmpty,
              configuration.displays.values.allSatisfy(Self.supports) else {
            throw DynamicLockScreenError.unsupportedWallpaper
        }
        for display in configuration.displays.values {
            guard FileManager.default.isReadableFile(atPath: display.entryPath),
                  FileManager.default.isReadableFile(atPath: display.renderDirectory) else {
                throw MirageLockBridge.failure("Stored lock screen files are not readable: \(display.entryPath)")
            }
        }
        if configuration.enabled != true {
            configuration.enabled = true
            try JSONEncoder().encode(configuration).write(to: configurationURL, options: .atomic)
        }
        return true
    }

    private func notifyConfigurationChanged() {
        Self.postConfigurationChanged()
    }

    private nonisolated static func postConfigurationChanged() {
        let center = CFNotificationCenterGetDarwinNotifyCenter()
        CFNotificationCenterPostNotification(
            center,
            CFNotificationName(MirageLockBridge.configurationNotification as CFString),
            nil,
            nil,
            true
        )
    }

    private func notifyDesktopFallbackChanged() {
        CFNotificationCenterPostNotification(
            CFNotificationCenterGetDarwinNotifyCenter(),
            CFNotificationName(MirageLockBridge.desktopFallbackNotification as CFString),
            nil,
            nil,
            true
        )
    }

    func refreshExtension() {
        notifyConfigurationChanged()
        notifyDesktopFallbackChanged()
    }
}

enum DynamicLockScreenError: LocalizedError {
    case notEnabled
    case noWallpaper
    case unsupportedWallpaper
    case untrustedWebWallpaper
    case appGroupUnavailable
    case fullDiskAccessRequired
    case previewUnavailable

    var errorDescription: String? {
        switch self {
        case .notEnabled: return L("请先开启动态锁屏并完成确认")
        case .noWallpaper: return L("请先播放一张壁纸")
        case .unsupportedWallpaper: return L("当前壁纸不能用作动态锁屏")
        case .untrustedWebWallpaper: return L("请先在 Mirage 中信任此网页壁纸，再将它设为动态锁屏")
        case .appGroupUnavailable: return L("动态锁屏共享容器不可用")
        case .fullDiskAccessRequired: return L("动态锁屏需要完全磁盘访问权限")
        case .previewUnavailable: return L("动态锁屏预览生成失败，请重试；详细原因已写入日志")
        }
    }
}
