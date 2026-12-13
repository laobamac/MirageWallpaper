//
//  Mirage Wallpaper
//
//  Copyright © 2026 王孝慈. All rights reserved.
//

import AppKit
import Foundation
import QuartzCore

private final class MirageLockContext {
    let id: UInt32
    let wallpaperID: UUID?
    let context: CAContext
    let rootLayer: CALayer
    var renderer: MirageLockRenderer?
    let displayID: UInt32
    let displayKey: String?
    let configurationKey: String?
    let isPreview: Bool

    init(id: UInt32, wallpaperID: UUID?, context: CAContext, rootLayer: CALayer,
         renderer: MirageLockRenderer?, displayID: UInt32, displayKey: String?,
         configurationKey: String?, isPreview: Bool) {
        self.id = id
        self.wallpaperID = wallpaperID
        self.context = context
        self.rootLayer = rootLayer
        self.renderer = renderer
        self.displayID = displayID
        self.displayKey = displayKey
        self.configurationKey = configurationKey
        self.isPreview = isPreview
    }
}

final class MirageWallpaperXPCHandler: NSObject, WallpaperExtensionXPCProtocol {
    var agentProxy: WallpaperExtensionProxyXPCProtocol?
    private var contexts: [UInt32: MirageLockContext] = [:]
    private let lock = NSLock()
    private var observer: UnsafeMutableRawPointer?
    private var lockObservers: [NSObjectProtocol] = []
    private var sleepObservers: [NSObjectProtocol] = []
    private var wakeObservers: [NSObjectProtocol] = []
    private var displaysObserver: NSObjectProtocol?
    private var sleeping = false
    private var wakeCheck: DispatchWorkItem?
    private var wakeGeneration = UUID()
    private var lastWake: ContinuousClock.Instant?
    private var needsSessionCheck = false
    private static let wakeChecks: [TimeInterval] = [0, 0.15, 0.5, 1.2, 2.5, 5]
    private enum Presentation {
        case desktop, locked, unlocking
    }
    private var presentation: Presentation = .desktop
    private var unlockTimeout: DispatchWorkItem?
    private var invalidated = false
    private let instanceID = UUID()
    private var settingsRequestID = UUID()
    private var configurationDigest: String?
    private var settingsReady = false
    private var settingsError: String?
    private var settingsAcknowledged = false
    private var snapshotRevision: UUID?
    private var snapshotRequestID: UUID?
    private var snapshotError: String?
    private var rendererErrors: [UInt32: String] = [:]
    private var readyContexts: Set<UInt32> = []
    private var renderedConfigurationDigest: String?

    override init() {
        super.init()
        if let remaining = Self.desktopHandoffRemaining() {
            setPresentation(.unlocking, timeout: remaining)
        } else if Self.currentScreenLockState() == true {
            presentation = .locked
        }
        let retained = Unmanaged.passRetained(self).toOpaque()
        observer = retained
        let center = CFNotificationCenterGetDarwinNotifyCenter()
        CFNotificationCenterAddObserver(center, retained, { _, object, _, _, _ in
            guard let object else { return }
            Unmanaged<MirageWallpaperXPCHandler>.fromOpaque(object).takeUnretainedValue().reloadContexts()
        }, MirageLockBridge.configurationNotification as CFString, nil, .deliverImmediately)
        CFNotificationCenterAddObserver(center, retained, { _, object, _, _, _ in
            guard let object else { return }
            Unmanaged<MirageWallpaperXPCHandler>.fromOpaque(object).takeUnretainedValue().reloadPreviews()
        }, MirageLockBridge.previewNotification as CFString, nil, .deliverImmediately)
        CFNotificationCenterAddObserver(center, retained, { _, object, _, _, _ in
            guard let object else { return }
            Unmanaged<MirageWallpaperXPCHandler>.fromOpaque(object).takeUnretainedValue().reloadDesktopFallbacks()
        }, MirageLockBridge.desktopFallbackNotification as CFString, nil, .deliverImmediately)
        CFNotificationCenterAddObserver(center, retained, { _, object, _, _, _ in
            guard let object else { return }
            Unmanaged<MirageWallpaperXPCHandler>.fromOpaque(object).takeUnretainedValue().setLocked(true)
        }, MirageLockBridge.lockedNotification as CFString, nil, .deliverImmediately)
        CFNotificationCenterAddObserver(center, retained, { _, object, _, _, _ in
            guard let object else { return }
            Unmanaged<MirageWallpaperXPCHandler>.fromOpaque(object).takeUnretainedValue().setLocked(false)
        }, MirageLockBridge.unlockedNotification as CFString, nil, .deliverImmediately)
        CFNotificationCenterAddObserver(center, retained, { _, object, _, _, _ in
            guard let object else { return }
            Unmanaged<MirageWallpaperXPCHandler>.fromOpaque(object).takeUnretainedValue().finishUnlock()
        }, MirageLockBridge.desktopReadyNotification as CFString, nil, .deliverImmediately)
        CFNotificationCenterAddObserver(center, retained, { _, object, _, _, _ in
            guard let object else { return }
            Unmanaged<MirageWallpaperXPCHandler>.fromOpaque(object).takeUnretainedValue().beginWake("host")
        }, MirageLockBridge.wakeNotification as CFString, nil, .deliverImmediately)
        CFNotificationCenterAddObserver(center, retained, { _, object, _, _, _ in
            guard let object else { return }
            Unmanaged<MirageWallpaperXPCHandler>.fromOpaque(object).takeUnretainedValue().pauseForSleep(forwarded: true)
        }, MirageLockBridge.sleepNotification as CFString, nil, .deliverImmediately)
        CFNotificationCenterAddObserver(center, retained, { _, object, _, _, _ in
            guard let object else { return }
            Unmanaged<MirageWallpaperXPCHandler>.fromOpaque(object).takeUnretainedValue().reloadContexts()
        }, MirageLockBridge.probeNotification as CFString, nil, .deliverImmediately)
        let distributed = DistributedNotificationCenter.default()
        lockObservers = [
            distributed.addObserver(forName: NSNotification.Name("com.apple.screenIsLocked"), object: nil, queue: .main) { [weak self] _ in
                self?.setLocked(true)
            },
            distributed.addObserver(forName: NSNotification.Name("com.apple.screenIsUnlocked"), object: nil, queue: .main) { [weak self] _ in
                self?.setLocked(false)
            }
        ]
        let workspace = NSWorkspace.shared.notificationCenter
        sleepObservers = [
            workspace.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { [weak self] _ in
                self?.pauseForSleep()
            },
            workspace.addObserver(forName: NSWorkspace.screensDidSleepNotification, object: nil, queue: .main) { [weak self] _ in
                self?.pauseForSleep()
            }
        ]
        wakeObservers = [
            workspace.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
                self?.beginWake("system")
            },
            workspace.addObserver(forName: NSWorkspace.screensDidWakeNotification, object: nil, queue: .main) { [weak self] _ in
                self?.beginWake("screens")
            }
        ]
        displaysObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in self?.resumePendingDisplays() }
    }

    deinit {
        let distributed = DistributedNotificationCenter.default()
        lockObservers.forEach { distributed.removeObserver($0) }
        let workspace = NSWorkspace.shared.notificationCenter
        sleepObservers.forEach { workspace.removeObserver($0) }
        wakeObservers.forEach { workspace.removeObserver($0) }
        if let displaysObserver { NotificationCenter.default.removeObserver(displaysObserver) }
    }

    func invalidateAll() {
        let stop = { [self] in
            guard !invalidated else { return }
            invalidated = true
            cancelWakeChecks()
            unlockTimeout?.cancel()
            settingsRequestID = UUID()
            snapshotRequestID = nil
            agentProxy = nil
            if let observer {
                self.observer = nil
                CFNotificationCenterRemoveEveryObserver(CFNotificationCenterGetDarwinNotifyCenter(), observer)
                Unmanaged<MirageWallpaperXPCHandler>.fromOpaque(observer).release()
            }
            lock.lock()
            let values = Array(contexts.values)
            contexts.removeAll()
            lock.unlock()
            values.forEach { $0.renderer?.stop() }
            if let container = try? MirageLockBridge.containerURL() {
                try? FileManager.default.removeItem(at: MirageLockBridge.runtimeDirectory(in: container)
                    .appendingPathComponent("status-\(instanceID.uuidString).json"))
                MirageLockBridge.post(MirageLockBridge.statusNotification)
            }
        }
        if Thread.isMainThread { stop() } else { DispatchQueue.main.async(execute: stop) }
    }

    func connectionFailed(_ error: Error) {
        DispatchQueue.main.async { [weak self] in
            guard let self, !self.invalidated else { return }
            self.settingsReady = false
            self.settingsAcknowledged = false
            self.settingsError = error.localizedDescription
            self.publishHealth()
        }
    }

    func acquire(withId id: Any?, request: Any?, reply: @escaping (Any?, (any Error)?) -> Void) {
        guard #available(macOS 26.0, *) else {
            reply(nil, NSError(domain: "MirageWallpaperExtension", code: 1))
            return
        }
        let geometry = Self.geometry(from: request)
        let displayID = geometry.displayID ?? Self.firstDisplayID()
        guard let displayID else {
            reply(nil, NSError(domain: "MirageWallpaperExtension", code: 2))
            return
        }
        let size = geometry.size ?? CGSize(width: CGDisplayBounds(displayID).width, height: CGDisplayBounds(displayID).height)
        let scale = geometry.scale ?? 1
        let presentationMode = Self.enumCase(named: "presentationMode", in: request)
        let isPreview = Self.field(named: "isPreview", in: request) as? Bool ?? false
        let configurationKey = (Self.field(named: "configuration", in: request) as? Data)
            .flatMap { String(data: $0, encoding: .utf8) }
        let work = {
            guard !self.invalidated else {
                reply(nil, MirageLockBridge.failure("Wallpaper connection is invalidated"))
                return
            }
            if !isPreview { self.updateAgentPresentation(presentationMode) }
            let options: [String: Any] = ["displayId": NSNumber(value: displayID)]
            guard let context = CAContext.perform(NSSelectorFromString("remoteContextWithOptions:"), with: options)?.takeUnretainedValue() as? CAContext,
                  context.contextId != 0,
                  let remote = Self.remoteContextObject(context.contextId) else {
                reply(nil, NSError(domain: "MirageWallpaperExtension", code: 3))
                return
            }
            let rootLayer = CALayer()
            rootLayer.frame = CGRect(origin: .zero, size: size)
            rootLayer.contentsScale = scale
            rootLayer.backgroundColor = NSColor.black.cgColor
            let identifier = self.contextID(from: id) ?? context.contextId
            let displayKey = wallpaperDisplayKey(displayID)
            let configuration = Self.loadConfiguration()
            let renderer: MirageLockRenderer?
            if isPreview {
                renderer = nil
            } else {
                let entry = configuration?.display(for: displayID, displayKey: displayKey,
                                                   selectedKey: configurationKey)
                guard let activeRenderer = self.renderer(
                    for: entry, rootLayer: rootLayer, size: size, scale: scale,
                    enabled: configuration?.enabled != false, displayID: displayID, contextID: identifier) else {
                    self.reloadSettings()
                    reply(nil, MirageLockBridge.failure("Lock screen configuration is unavailable"))
                    return
                }
                renderer = activeRenderer
            }
            let active = MirageLockContext(
                id: identifier, wallpaperID: Self.uuid(from: id), context: context, rootLayer: rootLayer,
                renderer: renderer, displayID: displayID, displayKey: displayKey,
                configurationKey: configurationKey, isPreview: isPreview)
            if isPreview, !self.updatePreview(active, configuration: configuration) {
                self.reloadSettings()
                reply(nil, MirageLockBridge.failure("Rendered wallpaper preview is unavailable"))
                return
            }
            self.lock.lock()
            let previous = self.contexts[identifier]?.renderer
            self.contexts[identifier] = active
            self.lock.unlock()
            self.readyContexts.remove(identifier)
            self.rendererErrors.removeValue(forKey: identifier)
            previous?.stop()
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            context.layer = rootLayer
            CATransaction.commit()
            CATransaction.flush()
            reply(remote, nil)
            self.reloadSettings()
            if !isPreview { self.resumePendingDisplays() }
        }
        if Thread.isMainThread { work() } else { DispatchQueue.main.async(execute: work) }
    }

    func update(withId id: Any?, request: Any?, reply: @escaping ((any Error)?) -> Void) {
        let mode = Self.enumCase(named: "presentationMode", in: request)
        let geometry = Self.geometry(from: request)
        let work = {
            if let identifier = self.contextID(from: id), let context = self.contexts[identifier], !context.isPreview {
                self.updateAgentPresentation(mode)
                let size = geometry.size ?? context.rootLayer.bounds.size
                let scale = geometry.scale ?? context.rootLayer.contentsScale
                if size.width.isFinite, size.height.isFinite, size.width >= 1, size.height >= 1,
                   scale.isFinite, scale > 0,
                   size != context.rootLayer.bounds.size || scale != context.rootLayer.contentsScale,
                   let configuration = Self.loadConfiguration(), let entry = self.display(for: context, configuration: configuration) {
                    self.replaceRenderer(in: context, entry: entry, size: size, scale: scale, enabled: configuration.enabled != false)
                    self.publishHealth()
                }
                self.resumePendingDisplays()
            }
            reply(nil)
        }
        if Thread.isMainThread { work() } else { DispatchQueue.main.async(execute: work) }
    }

    func invalidate(withId id: Any?, reply: @escaping ((any Error)?) -> Void) {
        let work = {
            let identifier = self.contextID(from: id)
            self.lock.lock()
            let removed = identifier.flatMap { self.contexts.removeValue(forKey: $0) }
            self.lock.unlock()
            removed?.renderer?.stop()
            if let identifier {
                self.readyContexts.remove(identifier)
                self.rendererErrors.removeValue(forKey: identifier)
            }
            self.publishHealth()
            reply(nil)
        }
        if Thread.isMainThread { work() } else { DispatchQueue.main.async(execute: work) }
    }

    func snapshot(withId id: Any?, reply: @escaping (Any?, (any Error)?) -> Void) {
        let work = {
            do {
                guard let configuration = Self.loadConfiguration() else {
                    throw MirageLockBridge.failure("Lock screen configuration is unavailable")
                }
                let active = self.contextID(from: id).flatMap { self.contexts[$0] }
                let displayID = active?.displayID ?? Self.firstDisplayID()
                let display = configuration.display(
                    for: displayID, displayKey: active?.displayKey ?? displayID.flatMap(wallpaperDisplayKey),
                    selectedKey: active?.configurationKey, isPreview: active?.isPreview == true)
                let showWallpaper = configuration.enabled != false &&
                    (active?.isPreview == true || self.presentation != .desktop)
                let cached = showWallpaper ? display.flatMap { active?.renderer?.cachedPreview(for: $0) } : nil
                NSLog("[MirageLock] snapshot display %u lockPreview=%d cached=%d", displayID ?? 0, showWallpaper, cached != nil)
                guard let snapshot = MirageSnapshotProvider.makeSnapshot(
                    for: display, showWallpaper: showWallpaper, cachedPreview: cached) else {
                    throw MirageLockBridge.failure("Unable to create wallpaper snapshot")
                }
                reply(snapshot, nil)
            } catch {
                NSLog("[MirageLock] snapshot failed: %@", error.localizedDescription)
                reply(nil, error)
            }
        }
        if Thread.isMainThread { work() } else { DispatchQueue.main.async(execute: work) }
    }

    func provideSettingsViewModels(withContentTypes types: Any?, reply: @escaping (Any?, (any Error)?) -> Void) {
        do {
            let stored = try MirageLockConfigurationStore.shared.load()
            reply(try buildMirageSettingsViewModels(configuration: stored.configuration), nil)
            DispatchQueue.main.async { [weak self] in self?.reloadSettings() }
        } catch {
            connectionFailed(error)
            reply(nil, error)
        }
    }

    func addChoiceRequest(withChoiceRequest request: Any?, onBehalfOfProcess process: Any?, reply: @escaping (Any?, (any Error)?) -> Void) {
        reply(nil, nil)
    }

    func removeChoiceRequest(withChoiceRequest request: Any?, reply: @escaping ((any Error)?) -> Void) { reply(nil) }
    func selectedChoicesDidChange(for id: Any?, reply: @escaping ((any Error)?) -> Void) { reloadContexts(); reply(nil) }
    func invokeContextMenuAction(withMenuItemID menuItemID: Any?, groupItemID: Any?, reply: @escaping ((any Error)?) -> Void) { reply(nil) }
    func isChoiceDownloaded(with choiceID: Any?, reply: @escaping (Bool, (any Error)?) -> Void) { reply(true, nil) }
    func download(withChoiceID choiceID: Any?, reply: @escaping ((any Error)?) -> Void) -> Any? { reply(nil); return nil }
    func pauseDownload(for choiceID: Any?, reply: @escaping ((any Error)?) -> Void) { reply(nil) }
    func cancelDownload(for choiceID: Any?, reply: @escaping ((any Error)?) -> Void) { reply(nil) }
    func resumeDownload(for choiceID: Any?, reply: @escaping ((any Error)?) -> Void) { reply(nil) }
    func removeDownload(for choiceID: Any?, reply: @escaping ((any Error)?) -> Void) { reply(nil) }
    func migrateSelectedChoice(for id: Any?, reply: @escaping (Any?, (any Error)?) -> Void) { reply(nil, nil) }
    func migrate(from: Any?, to: Any?, reply: @escaping ((any Error)?) -> Void) { reply(nil) }
    func skipShuffledContent(withId id: Any?, reply: @escaping ((any Error)?) -> Void) { reply(nil) }
    func canSkipShuffledContent(withId id: Any?, reply: @escaping (Bool, (any Error)?) -> Void) { reply(false, nil) }
    func handleDebugRequest(for request: Any?, reply: @escaping (Any?, (any Error)?) -> Void) { reply(nil, nil) }
    func handleNotification(withNamed name: Any?, reply: @escaping ((any Error)?) -> Void) { reply(nil) }

    private func reloadContexts() {
        guard Thread.isMainThread else {
            DispatchQueue.main.async { [weak self] in self?.reloadContexts() }
            return
        }
        guard !invalidated else { return }
        reloadSettings(invalidateSnapshots: true)
        lock.lock()
        let values = Array(contexts.values)
        lock.unlock()
        guard let stored = try? MirageLockConfigurationStore.shared.load() else { return }
        let digest = MirageLockBridge.digest(stored.data)
        guard renderedConfigurationDigest != digest else {
            publishHealth()
            return
        }
        renderedConfigurationDigest = digest
        let configuration = stored.configuration
        values.forEach { context in
            if context.isPreview {
                updatePreview(context, configuration: configuration)
                return
            }
            let entry = display(for: context, configuration: configuration)
            if let entry, let renderer = context.renderer,
               renderer.applyConfiguration(entry, enabled: configuration.enabled != false) {
                return
            }
            replaceRenderer(in: context, entry: entry, size: context.rootLayer.bounds.size,
                            scale: context.rootLayer.contentsScale, enabled: configuration.enabled != false)
        }
        resumePendingDisplays()
        publishHealth()
    }

    private func replaceRenderer(in context: MirageLockContext, entry: MirageLockDisplayConfiguration?,
                                 size: CGSize, scale: CGFloat, enabled: Bool) {
        readyContexts.remove(context.id)
        rendererErrors.removeValue(forKey: context.id)
        let previous = context.renderer
        let renderer = self.renderer(for: entry, rootLayer: context.rootLayer, size: size, scale: scale,
                                     enabled: enabled, displayID: context.displayID, contextID: context.id,
                                     prepareImmediately: presentation == .locked, replacing: previous)
        if renderer == nil { previous?.stop() }
        lock.lock()
        context.renderer = renderer
        lock.unlock()
    }

    private func reloadDesktopFallbacks() {
        guard Thread.isMainThread else {
            DispatchQueue.main.async { [weak self] in self?.reloadDesktopFallbacks() }
            return
        }
        guard let configuration = Self.loadConfiguration() else { return }
        lock.lock()
        let values = Array(contexts.values)
        lock.unlock()
        values.forEach { context in
            let entry = display(for: context, configuration: configuration)
            context.renderer?.updateDesktopFallback(path: entry?.desktopFallbackPath)
            if configuration.enabled == false {
                context.renderer?.setLocked(false)
            }
        }
        reloadSettings(invalidateSnapshots: true)
    }

    private func reloadPreviews() {
        guard Thread.isMainThread else {
            DispatchQueue.main.async { [weak self] in self?.reloadPreviews() }
            return
        }
        guard !invalidated else { return }
        let configuration = Self.loadConfiguration()
        lock.lock()
        let values = Array(contexts.values)
        lock.unlock()
        for context in values {
            if context.isPreview {
                updatePreview(context, configuration: configuration)
            } else if let entry = display(for: context, configuration: configuration) {
                context.renderer?.updateLockPreview(entry)
            }
        }
        reloadSettings(invalidateSnapshots: true)
    }

    private func display(for context: MirageLockContext,
                         configuration: MirageLockConfiguration?) -> MirageLockDisplayConfiguration? {
        configuration?.display(for: context.displayID, displayKey: context.displayKey,
                               selectedKey: context.configurationKey, isPreview: context.isPreview)
    }

    @discardableResult
    private func updatePreview(_ context: MirageLockContext, configuration: MirageLockConfiguration?) -> Bool {
        let entry = configuration?.enabled == false ? nil : display(for: context, configuration: configuration)
        guard let entry, let image = MirageSnapshotProvider.previewImage(for: entry)
                ?? MirageSnapshotProvider.safeBackground else { return false }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        context.rootLayer.contents = image
        context.rootLayer.contentsGravity = .resizeAspect
        context.rootLayer.masksToBounds = true
        CATransaction.commit()
        CATransaction.flush()
        return true
    }

    private static func canDraw(on id: CGDirectDisplayID) -> Bool {
        CGDisplayIsOnline(id) != 0 && CGDisplayIsActive(id) != 0 && CGDisplayIsAsleep(id) == 0
    }

    private func pauseForSleep(forwarded: Bool = false) {
        guard Thread.isMainThread else {
            DispatchQueue.main.async { [weak self] in self?.pauseForSleep(forwarded: forwarded) }
            return
        }
        guard !invalidated, !sleeping else { return }
        if forwarded, let lastWake, ContinuousClock.now - lastWake < .seconds(5),
           contexts.values.allSatisfy({ $0.isPreview || Self.canDraw(on: $0.displayID) }) { return }
        sleeping = true
        lastWake = nil
        cancelWakeChecks()
        suspendRenderers()
    }

    private func suspendRenderers() {
        NSLog("[MirageLock] %@ suspending %ld contexts", instanceID.uuidString, contexts.count)
        readyContexts.removeAll()
        rendererErrors.removeAll()
        for context in contexts.values { context.renderer?.prepareForSleep() }
        publishHealth()
    }

    private func cancelWakeChecks() {
        wakeGeneration = UUID()
        wakeCheck?.cancel()
        wakeCheck = nil
    }

    private func beginWake(_ source: String) {
        guard Thread.isMainThread else {
            DispatchQueue.main.async { [weak self] in self?.beginWake(source) }
            return
        }
        guard !invalidated else { return }
        let now = ContinuousClock.now
        if let lastWake, now - lastWake < .seconds(5) {
            resumePendingDisplays()
            return
        }
        lastWake = now
        cancelWakeChecks()
        if !sleeping { suspendRenderers() }
        sleeping = false
        needsSessionCheck = true
        NSLog("[MirageLock] %@ wake via %@, presentation %@", instanceID.uuidString, source, String(describing: presentation))
        checkWake(step: 0)
    }

    private func resumePendingDisplays() {
        guard !invalidated, !sleeping, wakeCheck == nil,
              contexts.values.contains(where: { $0.renderer?.waitingForDisplay == true }) else { return }
        checkWake(step: 0)
    }

    private func checkWake(step: Int) {
        guard !invalidated, !sleeping else { return }
        let previous = presentation
        if needsSessionCheck, let session = Self.currentScreenLockState() {
            needsSessionCheck = false
            if session, presentation == .desktop, Self.desktopHandoffRemaining() == nil {
                setPresentation(.locked)
            } else if !session, presentation == .locked {
                setPresentation(.unlocking)
            }
        }
        var pending = false
        var resumed = false
        for context in contexts.values {
            guard let renderer = context.renderer, renderer.waitingForDisplay else { continue }
            let id = context.displayID
            let active = Self.canDraw(on: id)
            let matches = context.displayKey == nil || wallpaperDisplayKey(id) == context.displayKey
            guard active, matches, context.context.contextId != 0 else {
                pending = true
                if step == 0 || step == Self.wakeChecks.count - 1 {
                    NSLog("[MirageLock] wake pending context %u display %u active=%d matched=%d remote=%u",
                          context.id, id, active, matches, context.context.contextId)
                }
                continue
            }
            guard renderer.recoverAfterWake() else { continue }
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            context.context.layer = context.rootLayer
            CATransaction.commit()
            CATransaction.flush()
            resumed = true
            NSLog("[MirageLock] wake resumed context %u display %u, presentation=%@ sessionPending=%d",
                  context.id, id, String(describing: presentation), needsSessionCheck)
        }
        if resumed, previous == presentation, presentation == .locked {
            snapshotRevision = UUID()
            refreshSnapshotState()
        }
        let next = step + 1
        guard next < Self.wakeChecks.count, pending || (needsSessionCheck && !contexts.isEmpty) else { return }
        let work = DispatchWorkItem { [weak self, wakeGeneration] in
            guard let self, self.wakeGeneration == wakeGeneration else { return }
            self.wakeCheck = nil
            self.checkWake(step: next)
        }
        wakeCheck = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.wakeChecks[next] - Self.wakeChecks[step], execute: work)
    }

    private func reloadSettings(invalidateSnapshots: Bool = false) {
        guard !invalidated, let proxy = agentProxy else { return }
        let requestID = UUID()
        settingsRequestID = requestID
        settingsReady = false
        settingsAcknowledged = false
        if invalidateSnapshots { snapshotRevision = UUID() }
        do {
            let stored = try MirageLockConfigurationStore.shared.load()
            let digest = MirageLockBridge.digest(stored.data)
            if configurationDigest != digest { snapshotRevision = UUID() }
            configurationDigest = digest
            let models = try buildMirageSettingsViewModels(configuration: stored.configuration)
            settingsError = nil
            proxy.updateSettingsViewModels(models) { [weak self] error in
                self?.completeSettingsUpdate(requestID: requestID, error: error)
            }
        } catch {
            configurationDigest = nil
            settingsError = error.localizedDescription
            NSLog("[MirageLock] settings refresh failed: %@", error.localizedDescription)
            publishHealth()
        }
    }

    private func completeSettingsUpdate(requestID: UUID, error: Error?) {
        DispatchQueue.main.async { [weak self] in
            guard let self, !self.invalidated, self.settingsRequestID == requestID else { return }
            self.settingsAcknowledged = error == nil
            self.settingsError = error?.localizedDescription
            if let error { NSLog("[MirageLock] settings refresh failed: %@", error.localizedDescription) }
            self.refreshSnapshotState()
        }
    }

    private func refreshSnapshotState() {
        settingsReady = settingsAcknowledged && snapshotRevision == nil && snapshotError == nil
        publishHealth()
        guard settingsAcknowledged, let revision = snapshotRevision,
              snapshotRequestID == nil, let proxy = agentProxy else { return }
        let requestID = UUID()
        snapshotRequestID = requestID
        proxy.invalidateSnapshots { [weak self] error in
            DispatchQueue.main.async {
                guard let self, !self.invalidated, self.snapshotRequestID == requestID else { return }
                self.snapshotRequestID = nil
                self.snapshotError = error?.localizedDescription
                if let error {
                    self.settingsReady = false
                    NSLog("[MirageLock] snapshot refresh failed: %@", error.localizedDescription)
                    self.publishHealth()
                    return
                }
                if self.snapshotRevision == revision { self.snapshotRevision = nil }
                self.refreshSnapshotState()
            }
        }
    }

    private func publishHealth() {
        guard !invalidated else { return }
        do {
            let container = try MirageLockBridge.containerURL()
            let probe = try MirageLockBridge.readProbe(in: container)
            let identity = MirageLockRuntimeIdentity.current
            let report = MirageLockReport(
                probeID: probe.id, instanceID: instanceID, processID: ProcessInfo.processInfo.processIdentifier,
                extensionPath: identity.path, fingerprint: identity.fingerprint, version: identity.version,
                configurationDigest: configurationDigest, settingsReady: settingsReady,
                readyDisplayIDs: readyContexts.compactMap { contexts[$0]?.displayID }.sorted(),
                error: settingsError ?? snapshotError ?? rendererErrors.sorted(by: { $0.key < $1.key }).first?.value)
            try report.write(in: container)
        } catch {
            if (error as NSError).code != NSFileReadNoSuchFileError {
                NSLog("[MirageLock] status reporting failed: %@", error.localizedDescription)
            }
        }
    }

    private func setLocked(_ locked: Bool) {
        guard Thread.isMainThread else {
            DispatchQueue.main.async { [weak self] in self?.setLocked(locked) }
            return
        }
        needsSessionCheck = false
        if locked {
            setPresentation(.locked)
            resumePendingDisplays()
        } else if presentation == .locked {
            setPresentation(.unlocking)
        } else if presentation == .desktop, let remaining = Self.desktopHandoffRemaining() {
            setPresentation(.unlocking, timeout: remaining)
        }
    }

    private func updateAgentPresentation(_ mode: String?) {
        let sessionLocked = Self.currentScreenLockState()
        if presentation == .desktop && (sessionLocked == true || (sessionLocked == nil && mode == "locked")) {
            setLocked(true)
        } else if presentation == .locked, mode != nil, mode != "locked", sessionLocked == false {
            setLocked(false)
        }
    }

    private func finishUnlock() {
        guard Thread.isMainThread else {
            DispatchQueue.main.async { [weak self] in self?.finishUnlock() }
            return
        }
        if presentation == .unlocking || (presentation == .locked && Self.currentScreenLockState() == false) {
            needsSessionCheck = false
            setPresentation(.desktop)
        }
    }

    private static func desktopHandoffRemaining() -> TimeInterval? {
        guard let container = try? MirageLockBridge.containerURL() else { return nil }
        return MirageLockBridge.desktopHandoffRemaining(in: container)
    }

    private func setPresentation(_ newValue: Presentation, timeout: TimeInterval = MirageLockBridge.desktopHandoffTimeout) {
        guard !invalidated, presentation != newValue else { return }
        presentation = newValue
        unlockTimeout?.cancel()
        unlockTimeout = nil
        if newValue == .unlocking {
            let work = DispatchWorkItem { [weak self] in self?.finishUnlock() }
            unlockTimeout = work
            DispatchQueue.main.asyncAfter(deadline: .now() + timeout, execute: work)
        }
        lock.lock()
        let values = Array(contexts.values)
        lock.unlock()
        values.forEach {
            $0.renderer?.setLocked(newValue == .locked, holdsLockPreview: newValue == .unlocking)
            if newValue != .locked {
                if $0.renderer?.isWeb == true { readyContexts.remove($0.id) }
                rendererErrors.removeValue(forKey: $0.id)
            }
        }
        if newValue != .unlocking {
            snapshotRevision = UUID()
            refreshSnapshotState()
        }
        NSLog("[MirageLock] presentation: %@", String(describing: newValue))
    }

    private func renderer(for entry: MirageLockDisplayConfiguration?, rootLayer: CALayer,
                          size: CGSize, scale: CGFloat, enabled: Bool, displayID: UInt32, contextID: UInt32,
                          prepareImmediately: Bool = true,
                          replacing previous: MirageLockRenderer? = nil) -> MirageLockRenderer? {
        guard let entry else { return nil }
        let instanceID = UUID()
        let deferRendering = sleeping || previous?.waitingForDisplay == true || !Self.canDraw(on: displayID)
        return MirageLockRenderer(
            rootLayer: rootLayer, size: size, scale: scale,
            configuration: entry, displayID: displayID,
            locked: presentation == .locked,
            dynamicEnabled: enabled,
            holdsLockPreview: presentation == .unlocking,
            prepareImmediately: prepareImmediately, sleeping: deferRendering, replacing: previous, instanceID: instanceID,
            onStateChange: { [weak self] error in
                guard let self, !self.invalidated,
                      self.contexts[contextID]?.renderer?.instanceID == instanceID else { return }
                if let error {
                    self.rendererErrors[contextID] = error
                    self.readyContexts.remove(contextID)
                } else {
                    self.rendererErrors.removeValue(forKey: contextID)
                    self.readyContexts.insert(contextID)
                }
                self.publishHealth()
            })
    }

    private static func loadConfiguration() -> MirageLockConfiguration? {
        (try? MirageLockConfigurationStore.shared.load().configuration)
            ?? MirageLockConfigurationStore.shared.lastKnownConfiguration
    }

    private static func remoteContextObject(_ id: UInt32) -> AnyObject? {
        guard let cls = objc_getClass("WallpaperRemoteContextXPC") as? AnyClass,
              let raw = class_createInstance(cls, 0) else { return nil }
        let object = raw as AnyObject
        if object.responds(to: NSSelectorFromString("setBox:")) || object.responds(to: NSSelectorFromString("setContextId:")) {
            object.setValue(NSNumber(value: id), forKey: "box")
            return object
        }
        guard let ivar = class_getInstanceVariable(cls, "box") else { return object }
        let offset = ivar_getOffset(ivar)
        guard offset + MemoryLayout<UInt32>.size <= class_getInstanceSize(cls) else { return object }
        Unmanaged.passUnretained(object).toOpaque().advanced(by: offset).storeBytes(of: id, as: UInt32.self)
        return object
    }

    private static func firstDisplayID() -> UInt32? {
        var count: UInt32 = 0
        guard CGGetActiveDisplayList(0, nil, &count) == .success, count > 0 else { return nil }
        var ids = [CGDirectDisplayID](repeating: 0, count: Int(count))
        guard CGGetActiveDisplayList(count, &ids, &count) == .success else { return nil }
        let main = CGMainDisplayID()
        return ids.contains(main) ? main : ids.first
    }

    private static func currentScreenLockState() -> Bool? {
        guard let session = CGSessionCopyCurrentDictionary() as? [String: Any] else { return nil }
        for key in ["CGSSessionScreenIsLocked", "kCGSSessionScreenIsLocked"] {
            if let value = session[key] as? NSNumber { return value.boolValue }
            if let value = session[key] as? Bool { return value }
        }
        return nil
    }

    private func contextID(from value: Any?) -> UInt32? {
        guard let uuid = Self.uuid(from: value) else { return Self.uint32(from: value) }
        lock.lock()
        defer { lock.unlock() }
        return contexts.values.first { $0.wallpaperID == uuid }?.id
    }

    private static func uuid(from value: Any?) -> UUID? {
        value as? UUID ?? field(named: "id", in: value) as? UUID
    }

    private static func uint32(from value: Any?) -> UInt32? {
        guard let value else { return nil }
        if let number = value as? NSNumber { return number.uint32Value }
        func find(_ value: Any, depth: Int) -> UInt32? {
            guard depth < 5 else { return nil }
            if let number = value as? NSNumber { return number.uint32Value }
            let mirror = Mirror(reflecting: value)
            for child in mirror.children {
                if ["box", "contextId", "contextID"].contains(child.label ?? ""),
                   let number = child.value as? NSNumber {
                    return number.uint32Value
                }
                if let found = find(child.value, depth: depth + 1) { return found }
            }
            return nil
        }
        return find(value, depth: 0)
    }

    private static func geometry(from request: Any?) -> (displayID: UInt32?, size: CGSize?, scale: CGFloat?) {
        let displayID = field(named: "directDisplayID", in: request) as? UInt32
            ?? field(named: "displayID", in: request) as? UInt32
        let size = field(named: "size", in: request) as? CGSize
        let scale = (field(named: "scaleFactor", in: request) as? NSNumber).map { CGFloat($0.doubleValue) }
        return (displayID, size.flatMap { $0.width > 0 && $0.height > 0 ? $0 : nil },
                scale.flatMap { $0 > 0 ? $0 : nil })
    }

    private static func enumCase(named name: String, in value: Any?) -> String? {
        guard let found = field(named: name, in: value) else { return nil }
        let mirror = Mirror(reflecting: found)
        if mirror.displayStyle == .enum, let label = mirror.children.first?.label { return label }
        return String(describing: found).split(separator: "(").first.map(String.init)
    }

    private static func field(named name: String, in value: Any?, depth: Int = 0) -> Any? {
        guard let value, depth < 8 else { return nil }
        for child in Mirror(reflecting: value).children {
            if child.label == name {
                var result = child.value
                while Mirror(reflecting: result).displayStyle == .optional {
                    guard let wrapped = Mirror(reflecting: result).children.first else { return nil }
                    result = wrapped.value
                }
                return result
            }
            if let result = field(named: name, in: child.value, depth: depth + 1) { return result }
        }
        return nil
    }
}
