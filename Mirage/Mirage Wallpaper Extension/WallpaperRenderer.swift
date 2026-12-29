//
//  Mirage Wallpaper
//
//  Copyright © 2026 王孝慈. All rights reserved.
//

import AVFoundation
import AppKit
import CoreMedia
import CoreVideo
import Darwin
import Foundation
import ImageIO

private extension MirageLockDisplayConfiguration {
    var webConfiguration: MirageWebWallpaperConfiguration? {
        guard kind == "web", webTrusted == true else { return nil }
        return MirageWebWallpaperConfiguration(
            renderDirectory: renderDirectory, entryPath: entryPath,
            assetOverlayDirectories: assetOverlayDirectories ?? [], rawProperties: rawProperties.mapValues(\.foundationValue),
            colorAdjustment: colorAdjustment ?? .init(), fps: fps, loadFromMemory: loadFromMemory ?? false)
    }
}

private enum MirageHostApplication {
    static var contentsURL: URL {
        Bundle.main.bundleURL.appendingPathComponent("Contents", isDirectory: true)
    }

    static var sceneLibraryURL: URL {
        contentsURL.appendingPathComponent("Frameworks/libMirageSceneSaver.dylib")
    }

    static var webLibraryURL: URL {
        contentsURL.appendingPathComponent("Frameworks/libMirageWebSaver.dylib")
    }

    static var assetsURL: URL {
        contentsURL.appendingPathComponent("Resources/assets", isDirectory: true)
    }

    static var vulkanICDURL: URL {
        contentsURL.appendingPathComponent("Resources/vulkan/icd.d/MoltenVK_icd.json")
    }
}

private final class MirageSceneLibrary {
    typealias Create = @convention(c) (UnsafeMutableRawPointer?, UnsafePointer<CChar>?, UnsafePointer<CChar>?, UnsafePointer<CChar>?, UInt32, UInt32, UInt32, UnsafePointer<CChar>?, Double, Double, UnsafePointer<CChar>?) -> UnsafeMutableRawPointer?
    typealias SetPaused = @convention(c) (UnsafeMutableRawPointer?, Int32) -> Void
    typealias FirstFrameCallback = @convention(c) (UnsafeMutableRawPointer?) -> Void
    typealias SetFirstFrame = @convention(c) (UnsafeMutableRawPointer?, FirstFrameCallback?, UnsafeMutableRawPointer?) -> Void
    typealias Destroy = @convention(c) (UnsafeMutableRawPointer?) -> Void

    let handle: UnsafeMutableRawPointer
    let create: Create
    let setPaused: SetPaused
    let setFirstFrame: SetFirstFrame
    let destroy: Destroy

    init?() {
        let candidates = [MirageHostApplication.sceneLibraryURL]
        for url in candidates where FileManager.default.fileExists(atPath: url.path) {
            guard let handle = dlopen(url.path, RTLD_NOW | RTLD_LOCAL),
                  let create = dlsym(handle, "MirageSceneDesktopCreateWithRuntime"),
                  let pause = dlsym(handle, "MirageSceneDesktopSetPaused"),
                  let firstFrame = dlsym(handle, "MirageSceneDesktopSetFirstFrameCallback"),
                  let destroy = dlsym(handle, "MirageSceneDesktopDestroy") else { continue }
            self.handle = handle
            self.create = unsafeBitCast(create, to: Create.self)
            self.setPaused = unsafeBitCast(pause, to: SetPaused.self)
            self.setFirstFrame = unsafeBitCast(firstFrame, to: SetFirstFrame.self)
            self.destroy = unsafeBitCast(destroy, to: Destroy.self)
            return
        }
        return nil
    }

    deinit { dlclose(handle) }
}

final class MirageLockRenderer {
    private final class FrameSignal: @unchecked Sendable {
        private(set) weak var renderer: MirageLockRenderer?

        init(renderer: MirageLockRenderer) {
            self.renderer = renderer
        }
    }

    let instanceID: UUID
    private var previousRenderer: MirageLockRenderer?
    private let rootLayer: CALayer
    private let lockPreviewLayer = CALayer()
    private var lockPreviewPath: String?
    private var configuration: MirageLockDisplayConfiguration
    private let renderSize: CGSize
    private let outputDisplayID: CGDirectDisplayID
    private var player: AVQueuePlayer?
    private var looper: AVPlayerLooper?
    private var memoryAssetLoader: MirageMemoryVideoAssetLoader?
    private var playerLayer: AVPlayerLayer?
    private var videoLayout: WallpaperVideoLayout?
    private var desktopLayer: AVSampleBufferDisplayLayer?
    private var desktopImageLayer: CALayer?
    private var desktopFallbackPath: String?
    private var readyObservation: NSKeyValueObservation?
    private var videoLoadTask: Task<Void, Never>?
    private var playbackObservations: [NSKeyValueObservation] = []
    private enum Phase { case idle, sleeping, starting, ready, retrying, fallback, stopped }
    private var phase: Phase = .idle
    private var attempt = UUID()
    private var startedAt: TimeInterval = 0
    private var deadline: DispatchWorkItem?
    private var retry: DispatchWorkItem?
    private var retries = 0
    var waitingForDisplay: Bool { phase == .sleeping }
    private var webCapture: MirageWebFrameSession?
    private var webLayer: AVSampleBufferDisplayLayer?
    private var webReadyObserver: NSObjectProtocol?
    private var isPaused = false
    private var previewImage: CGImage?

    func applyConfiguration(_ value: MirageLockDisplayConfiguration, enabled: Bool) -> Bool {
        guard dynamicEnabled == enabled, matchesPreview(value) else { return false }
        if configuration.renderIdentity != value.renderIdentity {
            guard let current = configuration.webConfiguration, let updated = value.webConfiguration,
                  current.hasSameResources(as: updated), current.fps == updated.fps else { return false }
            if let webCapture, !MainActor.assumeIsolated({ webCapture.update(updated) }) { return false }
        }
        configuration = value
        updateDesktopFallback(path: value.desktopFallbackPath)
        updateLockPreview(value)
        return true
    }
    private var isLocked: Bool
    private var holdsLockPreview = false
    private let dynamicEnabled: Bool
    private var picture: WallpaperPictureLayer?
    private let isVideo: Bool
    var isWeb: Bool { configuration.kind == "web" }
    private var sceneLibrary: MirageSceneLibrary?
    private var sceneEngine: UnsafeMutableRawPointer?
    private var sceneStart: DispatchWorkItem?
    private var sceneFrameSignal: FrameSignal?
    private let onStateChange: (String?) -> Void

    init(rootLayer: CALayer, size: CGSize, scale: CGFloat,
         configuration: MirageLockDisplayConfiguration, displayID: CGDirectDisplayID, locked: Bool,
         dynamicEnabled: Bool, holdsLockPreview: Bool = false, prepareImmediately: Bool = true,
         sleeping: Bool = false,
         replacing previous: MirageLockRenderer? = nil, instanceID: UUID = UUID(),
         onStateChange: @escaping (String?) -> Void = { _ in }) {
        let contentLayer = CALayer()
        self.rootLayer = contentLayer
        self.instanceID = instanceID
        if locked && dynamicEnabled && !sleeping && previous?.matchesPreview(configuration) == true {
            previousRenderer = previous?.detachVisiblePredecessor()
        } else {
            previous?.stop()
        }
        contentLayer.opacity = previousRenderer == nil ? 1 : 0
        contentLayer.frame = CGRect(origin: .zero, size: size)
        contentLayer.contentsScale = scale
        contentLayer.masksToBounds = true
        rootLayer.addSublayer(contentLayer)
        self.configuration = configuration
        self.renderSize = size
        self.outputDisplayID = displayID
        self.isLocked = locked && dynamicEnabled
        self.dynamicEnabled = dynamicEnabled
        self.isVideo = configuration.kind == "video"
        self.onStateChange = onStateChange
        rootLayer.frame = CGRect(origin: .zero, size: size)
        rootLayer.contentsScale = scale
        rootLayer.masksToBounds = true
        self.holdsLockPreview = holdsLockPreview && dynamicEnabled
        lockPreviewLayer.frame = contentLayer.bounds
        lockPreviewLayer.contentsScale = scale
        lockPreviewLayer.contentsGravity = .resizeAspectFill
        lockPreviewLayer.backgroundColor = CGColor(gray: 0.16, alpha: 1)
        lockPreviewLayer.zPosition = 1_000_001
        contentLayer.addSublayer(lockPreviewLayer)
        phase = sleeping ? .sleeping : .idle
        if let previous, previous.matchesPreview(configuration) {
            previewImage = previous.previewImage
            lockPreviewPath = previous.lockPreviewPath
        }
        updateLockPreview(configuration)
        updateDesktopFallback(path: configuration.desktopFallbackPath)
        updateLayerVisibility()
        if !isLocked && prepareImmediately && !holdsLockPreview { startRendering() }
        setLocked(locked, holdsLockPreview: holdsLockPreview)
    }

    private func detachVisiblePredecessor() -> MirageLockRenderer {
        if let previous = previousRenderer {
            previousRenderer = nil
            stop()
            return previous.detachVisiblePredecessor()
        }
        prepareForSleep()
        return self
    }

    private func finishReplacement() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        rootLayer.opacity = 1
        CATransaction.commit()
        previousRenderer?.stop()
        previousRenderer = nil
    }

    private func startRendering() {
        guard phase == .idle, dynamicEnabled, !isWeb || isLocked else { return }
        phase = .starting
        attempt = UUID()
        startedAt = ProcessInfo.processInfo.systemUptime
        if isLocked { armDeadline() }
        switch configuration.kind {
        case "image":
            let url = URL(fileURLWithPath: configuration.entryPath)
            let adjustment = configuration.colorAdjustment ?? .init()
            DispatchQueue.global(qos: .userInitiated).async { [weak self, attempt] in
                let image = WallpaperPicture.load(url, adjustment: adjustment)
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.attempt == attempt, self.phase == .starting else { return }
                    guard let image else { self.renderFailed("Image decoding failed"); return }
                    self.rootLayer.backgroundColor = CGColor(gray: 0, alpha: 1)
                    self.picture = WallpaperPictureLayer(image, in: self.rootLayer,
                        fillMode: self.configuration.fillMode, position: self.configuration.position ?? .center,
                        blurPortraitImages: self.configuration.blurPortraitImages ?? false)
                    self.firstFrameReady()
                }
            }
        case "video": loadVideo(configuration)
        case "scene":
            let work = DispatchWorkItem { [weak self, attempt] in
                guard let self, self.attempt == attempt, self.phase == .starting else { return }
                self.sceneStart = nil
                self.loadScene(self.configuration, size: self.renderSize)
            }
            sceneStart = work
            DispatchQueue.main.async(execute: work)
        case "web":
            MainActor.assumeIsolated { loadWeb() }
        default: break
        }
    }

    @MainActor
    private func loadWeb() {
        guard let configuration = configuration.webConfiguration else {
            renderFailed("Web wallpaper configuration is unavailable")
            return
        }
        let layer = AVSampleBufferDisplayLayer()
        layer.frame = rootLayer.bounds
        layer.contentsScale = rootLayer.contentsScale
        layer.videoGravity = .resize
        layer.isOpaque = true
        rootLayer.addSublayer(layer)
        webLayer = layer
        let signal = FrameSignal(renderer: self)
        webReadyObserver = NotificationCenter.default.addObserver(
            forName: .AVSampleBufferDisplayLayerReadyForDisplayDidChange, object: layer, queue: .main
        ) { notification in
            guard let layer = notification.object as? AVSampleBufferDisplayLayer else { return }
            signal.renderer?.webDidBecomeReady(layer)
        }
        let capture = MirageWebFrameSession()
        webCapture = capture
        capture.start(configuration: configuration, libraryURL: MirageHostApplication.webLibraryURL,
                      displayID: outputDisplayID, size: renderSize, scale: rootLayer.contentsScale,
                      frameHandler: { [weak self, weak layer] sample in
            guard let self, let layer, self.webLayer === layer, self.isLocked, !self.isPaused else { return }
            let renderer = layer.sampleBufferRenderer
            if renderer.requiresFlushToResumeDecoding {
                self.renderFailed(renderer.error?.localizedDescription ?? "Web wallpaper frame renderer requires recovery")
            } else if renderer.isReadyForMoreMediaData {
                Self.setDisplayImmediately(sample)
                renderer.enqueue(sample)
                self.webDidBecomeReady(layer)
            }
        }, failureHandler: { [weak self, weak layer] error in
            guard let self, let layer, self.webLayer === layer else { return }
            self.renderFailed(error.localizedDescription)
        })
    }

    private func webDidBecomeReady(_ layer: AVSampleBufferDisplayLayer) {
        guard webLayer === layer, webCapture != nil, isLocked, !isPaused, layer.isReadyForDisplay else { return }
        firstFrameReady()
    }

    private func loadVideo(_ configuration: MirageLockDisplayConfiguration) {
        videoLoadTask?.cancel()
        let loadID = attempt
        let entryURL = URL(fileURLWithPath: configuration.entryPath)
        let loadFromMemory = configuration.loadFromMemory ?? false
        let fillMode = configuration.fillMode
        let signal = FrameSignal(renderer: self)
        let fail: @Sendable (String) -> Void = { message in
            DispatchQueue.main.async {
                guard let renderer = signal.renderer, renderer.attempt == loadID else { return }
                renderer.renderFailed(message)
            }
        }
        videoLoadTask = Task {
            let loader: MirageMemoryVideoAssetLoader?
            let asset: AVURLAsset
            if loadFromMemory {
                do {
                    let candidate = try MirageMemoryVideoAssetLoader(fileURL: entryURL)
                    loader = candidate
                    asset = candidate.makeAsset()
                } catch {
                    NSLog("[MirageLock] in-memory video load failed: %@", error.localizedDescription)
                    loader = nil
                    asset = AVURLAsset(url: entryURL)
                }
            } else {
                loader = nil
                asset = AVURLAsset(url: entryURL)
            }

            guard let playable = try? await asset.load(.isPlayable), playable,
                  let duration = try? await asset.load(.duration),
                  duration.isNumeric, CMTimeCompare(duration, .zero) > 0,
                  let tracks = try? await asset.loadTracks(withMediaType: .video),
                  !tracks.isEmpty else {
                NSLog("[MirageLock] video asset is not playable: %@", entryURL.path)
                guard !Task.isCancelled else { return }
                fail("Video asset is not playable: \(entryURL.lastPathComponent)")
                return
            }
            var hdr = false
            for track in tracks {
                guard let decodable = try? await track.load(.isDecodable), decodable else {
                    NSLog("[MirageLock] video track is not decodable: %@", entryURL.path)
                    guard !Task.isCancelled else { return }
                    fail("Video track is not decodable: \(entryURL.lastPathComponent)")
                    return
                }
                if let characteristics = try? await track.load(.mediaCharacteristics), characteristics.contains(.containsHDRVideo) {
                    hdr = true
                }
            }
            guard !Task.isCancelled else { return }
            let item = AVPlayerItem(asset: asset)
            let colored = await withCheckedContinuation { continuation in
                WallpaperVideoColor.apply(configuration.colorAdjustment ?? .init(), to: item, hdr: hdr) {
                    continuation.resume(returning: $0)
                }
            }
            guard !Task.isCancelled else { return }
            guard colored else {
                fail("Video color composition failed")
                return
            }
            await MainActor.run {
                guard let self = signal.renderer, self.attempt == loadID, self.phase == .starting else { return }
                let player = AVQueuePlayer()
                player.automaticallyWaitsToMinimizeStalling = true
                player.isMuted = true
                let looper = AVPlayerLooper(player: player, templateItem: item)
                let layer = AVPlayerLayer(player: player)
                layer.frame = self.rootLayer.bounds
                self.rootLayer.addSublayer(layer)
                self.videoLayout = WallpaperVideoLayout(layer: layer, bounds: self.rootLayer.bounds,
                                                        fillMode: fillMode,
                                                        position: configuration.position ?? .center)
                self.player = player
                self.looper = looper
                self.memoryAssetLoader = loader
                self.playerLayer = layer
                self.readyObservation = layer.observe(\.isReadyForDisplay, options: [.initial, .new]) { _, _ in
                    DispatchQueue.main.async {
                        guard let renderer = signal.renderer, renderer.attempt == loadID else { return }
                        if renderer.playerLayer?.isReadyForDisplay == true {
                            renderer.firstFrameReady()
                        } else if renderer.phase == .ready {
                            renderer.phase = .starting
                            renderer.updateLayerVisibility()
                            if renderer.isLocked { renderer.armDeadline() }
                        }
                    }
                }
                self.playbackObservations = [
                    player.observe(\.status, options: [.initial, .new]) { player, _ in
                        if player.status == .failed { fail("Video player failed") }
                    },
                    looper.observe(\.status, options: [.initial, .new]) { looper, _ in
                        if looper.status == .failed { fail("Video loop failed") }
                    },
                    player.observe(\.currentItem?.status, options: [.initial, .new]) { player, _ in
                        if player.currentItem?.status == .failed { fail("Video item failed") }
                    }
                ]
                if !self.isPaused { player.playImmediately(atRate: configuration.playbackSpeed) }
            }
        }
    }

    private func loadScene(_ configuration: MirageLockDisplayConfiguration, size: CGSize) {
        let assetsURL = MirageHostApplication.assetsURL
        guard FileManager.default.fileExists(atPath: assetsURL.path),
              let library = MirageSceneLibrary() else {
            NSLog("[MirageLock] scene runtime unavailable")
            renderFailed("Scene runtime is unavailable")
            return
        }
        let icdURL = MirageHostApplication.vulkanICDURL
        guard FileManager.default.fileExists(atPath: icdURL.path) else {
            NSLog("[MirageLock] scene Vulkan ICD unavailable")
            renderFailed("Scene Vulkan ICD is unavailable")
            return
        }
        setenv("VK_ICD_FILENAMES", icdURL.path, 1)
        setenv("VK_DRIVER_FILES", icdURL.path, 1)
        let properties = configuration.rawProperties.mapValues { $0.foundationValue }
        let runtimeData = try? JSONSerialization.data(withJSONObject: [
            "speed": configuration.playbackSpeed, "scriptStorage": configuration.scriptStorage ?? [:],
            "colorAdjustment": (configuration.colorAdjustment ?? .init()).dictionary
        ], options: .sortedKeys)
        let runtimeJSON = runtimeData.flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
        guard let data = try? JSONSerialization.data(withJSONObject: properties, options: .sortedKeys),
              let json = String(data: data, encoding: .utf8) else {
            renderFailed("Scene properties are unavailable")
            return
        }
        let width = UInt32(max(1, min(size.width * rootLayer.contentsScale, 8192)))
        let height = UInt32(max(1, min(size.height * rootLayer.contentsScale, 8192)))
        let pointer = Unmanaged.passUnretained(rootLayer).toOpaque()
        let position = configuration.position ?? .center
        let engine = assetsURL.path.withCString { assets in
            configuration.entryPath.withCString { pkg in
                json.withCString { props in
                    configuration.fillMode.withCString { fill in
                        runtimeJSON.withCString { runtime in
                            library.create(pointer, assets, pkg, props, width, height,
                                           UInt32(max(10, min(configuration.fps, 60))), fill, position.x, position.y, runtime)
                        }
                    }
                }
            }
        }
        guard let engine else {
            NSLog("[MirageLock] scene engine creation failed: pkg=%@", configuration.entryPath)
            renderFailed("Scene engine creation failed")
            return
        }
        sceneLibrary = library
        sceneEngine = engine
        library.setPaused(engine, isPaused ? 1 : 0)
        let signal = FrameSignal(renderer: self)
        sceneFrameSignal = signal
        let callbackPointer = Unmanaged.passUnretained(signal).toOpaque()
        library.setFirstFrame(engine, Self.firstFrameCallback, callbackPointer)
        if isLocked { armDeadline() }
    }

    private func armDeadline() {
        guard phase == .starting, deadline == nil else { return }
        if configuration.kind == "scene", sceneEngine == nil { return }
        let work = DispatchWorkItem { [weak self, attempt] in
            guard let self, self.attempt == attempt, self.phase == .starting, self.isLocked else { return }
            self.renderFailed("\(self.configuration.kind) wallpaper first frame timed out")
        }
        deadline = work
        DispatchQueue.main.asyncAfter(deadline: .now() + (isWeb ? 26 : 15), execute: work)
    }

    private func cancelTimers() {
        deadline?.cancel()
        deadline = nil
        retry?.cancel()
        retry = nil
    }

    private func firstFrameReady() {
        guard phase == .starting else { return }
        cancelTimers()
        phase = .ready
        updateLayerVisibility()
        finishReplacement()
        NSLog("[MirageLock] %@ display %u first frame after %.3fs, retries %d", configuration.kind,
              outputDisplayID, ProcessInfo.processInfo.systemUptime - startedAt, retries)
        onStateChange(nil)
    }

    private func renderFailed(_ message: String) {
        guard phase == .starting || phase == .ready else { return }
        phase = .fallback
        updateLayerVisibility()
        finishReplacement()
        resetResources()
        NSLog("[MirageLock] display %u attempt %d: %@", outputDisplayID, retries + 1, message)
        onStateChange(message)
        guard isLocked, !isPaused, retries < 2 else { return }
        retries += 1
        phase = .retrying
        let work = DispatchWorkItem { [weak self, attempt] in
            guard let self, self.attempt == attempt, self.phase == .retrying, self.isLocked else { return }
            self.retry = nil
            self.phase = .idle
            self.startRendering()
        }
        retry = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Double(retries), execute: work)
    }

    func pause() {
        isPaused = true
        player?.pause()
        if let sceneEngine { sceneLibrary?.setPaused(sceneEngine, 1) }
        stopWebCapture()
    }

    func prepareForSleep() {
        guard phase != .sleeping, phase != .stopped else { return }
        phase = .sleeping
        cancelTimers()
        updateLayerVisibility()
        finishReplacement()
        pause()
    }

    func setLocked(_ locked: Bool, holdsLockPreview: Bool = false) {
        guard phase != .stopped else { return }
        let wasLocked = isLocked
        isLocked = locked && dynamicEnabled
        self.holdsLockPreview = holdsLockPreview && dynamicEnabled
        if isLocked {
            if phase != .sleeping {
                if !wasLocked && phase == .fallback { phase = .idle }
                isPaused = false
                startRendering()
                armDeadline()
                player?.playImmediately(atRate: configuration.playbackSpeed)
                if let sceneEngine { sceneLibrary?.setPaused(sceneEngine, 0) }
            }
        } else {
            cancelTimers()
            retries = 0
            pause()
            if phase != .sleeping && (isWeb || phase == .retrying || (wasLocked && phase == .starting)) {
                phase = .idle
                updateLayerVisibility()
                resetResources()
            }
            finishReplacement()
            if !self.holdsLockPreview && !isWeb && desktopLayer == nil {
                enqueueDesktopFallback(force: false)
            }
        }
        updateLayerVisibility()
    }

    private func updateLayerVisibility() {
        let dynamicReady = phase == .ready
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        desktopLayer?.opacity = isLocked || holdsLockPreview ? 0 : 1
        desktopImageLayer?.opacity = isLocked || holdsLockPreview ? 0 : 1
        lockPreviewLayer.opacity = (holdsLockPreview || isLocked) && !dynamicReady ? 1 : 0
        CATransaction.commit()
        CATransaction.flush()
    }

    private func matchesPreview(_ entry: MirageLockDisplayConfiguration) -> Bool {
        configuration.wallpaperID == entry.wallpaperID && configuration.displayID == entry.displayID &&
            configuration.displayKey == entry.displayKey
    }

    func cachedPreview(for entry: MirageLockDisplayConfiguration) -> CGImage? {
        guard matchesPreview(entry) else { return nil }
        updateLockPreview(entry)
        return previewImage
    }

    func updateLockPreview(_ entry: MirageLockDisplayConfiguration, reattach: Bool = false) {
        guard matchesPreview(entry) else { return }
        configuration.renderedPreviewPath = entry.renderedPreviewPath
        if previewImage == nil || lockPreviewPath != entry.renderedPreviewPath {
            loadLockPreview(entry)
        } else if !reattach && lockPreviewLayer.contents != nil {
            return
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        lockPreviewLayer.contents = previewImage ?? MirageSnapshotProvider.safeBackground
        CATransaction.commit()
        if dynamicEnabled, desktopFallbackPath == nil, !isLocked, !holdsLockPreview {
            if isWeb {
                desktopImageLayer?.contents = resolvedDesktopFallbackImage()
            } else if desktopLayer != nil {
                enqueueDesktopFallback(force: true)
            }
        }
    }

    private func loadLockPreview(_ entry: MirageLockDisplayConfiguration) {
        if let image = MirageSnapshotProvider.previewImage(for: entry) {
            previewImage = image
            lockPreviewPath = entry.renderedPreviewPath
        } else {
            NSLog("[MirageLock] display %u preview unavailable, using %@", outputDisplayID,
                  previewImage == nil ? "safe background" : "cached preview")
        }
    }

    private func resolvedDesktopFallbackImage() -> CGImage? {
        if let image = desktopFallbackPath.flatMap(Self.loadImage) { return image }
        if dynamicEnabled, let preview = previewImage ?? MirageSnapshotProvider.previewImage(for: configuration) {
            return preview
        }
        return Self.systemFallbackImage() ?? Self.solidImage()
    }

    func updateDesktopFallback(path: String?) {
        let needsLayer = isWeb ? desktopImageLayer == nil : desktopLayer == nil
        guard desktopFallbackPath != path || needsLayer else { return }
        desktopFallbackPath = path
        if isWeb {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            let layer = desktopImageLayer ?? CALayer()
            layer.frame = rootLayer.bounds
            layer.contentsScale = rootLayer.contentsScale
            layer.contentsGravity = .resizeAspectFill
            layer.zPosition = 1_000_000
            layer.contents = resolvedDesktopFallbackImage()
            layer.opacity = isLocked || holdsLockPreview ? 0 : 1
            if desktopImageLayer == nil { rootLayer.addSublayer(layer) }
            desktopImageLayer = layer
            CATransaction.commit()
            return
        }
        guard !isLocked, !holdsLockPreview else {
            desktopLayer?.removeFromSuperlayer()
            desktopLayer = nil
            return
        }
        enqueueDesktopFallback(force: false)
    }

    private func enqueueDesktopFallback(force: Bool) {
        guard let image = resolvedDesktopFallbackImage(),
              let sample = Self.makeStillSampleBuffer(from: image) else { return }
        let layer: AVSampleBufferDisplayLayer
        if let existing = desktopLayer {
            layer = existing
        } else {
            layer = AVSampleBufferDisplayLayer()
            layer.frame = rootLayer.bounds
            layer.contentsScale = rootLayer.contentsScale
            layer.videoGravity = .resizeAspectFill
            layer.isOpaque = true
            layer.zPosition = 1_000_000
            layer.opacity = isLocked || holdsLockPreview ? 0 : 1
            rootLayer.addSublayer(layer)
            desktopLayer = layer
        }
        Self.setDisplayImmediately(sample)
        if force { layer.sampleBufferRenderer.flush() }
        layer.sampleBufferRenderer.enqueue(sample)
    }

    @discardableResult
    func recoverAfterWake() -> Bool {
        guard phase == .sleeping else { return false }
        updateLockPreview(configuration, reattach: true)
        resetResources()
        retries = 0
        phase = .idle
        if !isWeb && !isLocked && !holdsLockPreview {
            enqueueDesktopFallback(force: true)
        } else if let desktopLayer {
            desktopLayer.removeFromSuperlayer()
            self.desktopLayer = nil
        }
        setLocked(isLocked, holdsLockPreview: holdsLockPreview)
        return true
    }

    private func resetResources() {
        attempt = UUID()
        cancelTimers()
        if configuration.kind == "image" {
            picture?.layer.removeFromSuperlayer()
            picture = nil
        } else if isVideo { resetVideoResources() }
        else if isWeb { resetWebResources() }
        else { resetSceneResources() }
    }

    private func resetVideoResources() {
        playbackObservations.removeAll()
        videoLayout = nil
        videoLoadTask?.cancel()
        videoLoadTask = nil
        readyObservation?.invalidate()
        readyObservation = nil
        player?.pause()
        looper?.disableLooping()
        player?.removeAllItems()
        looper = nil
        memoryAssetLoader = nil
        playerLayer?.removeFromSuperlayer()
        playerLayer = nil
        player = nil
    }

    private func resetSceneResources() {
        sceneStart?.cancel()
        sceneStart = nil
        if let sceneEngine {
            sceneLibrary?.setFirstFrame(sceneEngine, nil, nil)
            sceneLibrary?.destroy(sceneEngine)
        }
        sceneEngine = nil
        sceneLibrary = nil
        sceneFrameSignal = nil
    }

    private func stopWebCapture() {
        if let webCapture { MainActor.assumeIsolated { webCapture.stop() } }
        webCapture = nil
    }

    private func resetWebResources() {
        stopWebCapture()
        if let webReadyObserver { NotificationCenter.default.removeObserver(webReadyObserver) }
        webReadyObserver = nil
        webLayer?.removeFromSuperlayer()
        webLayer = nil
    }

    private static let firstFrameCallback: MirageSceneLibrary.FirstFrameCallback = { pointer in
        guard let pointer else { return }
        let signal = Unmanaged<FrameSignal>.fromOpaque(pointer).takeUnretainedValue()
        DispatchQueue.main.async {
            guard let renderer = signal.renderer, renderer.sceneFrameSignal === signal else { return }
            renderer.firstFrameReady()
        }
    }

    func stop() {
        previousRenderer?.stop()
        previousRenderer = nil
        phase = .stopped
        resetResources()
        desktopLayer?.sampleBufferRenderer.flush()
        desktopLayer?.removeFromSuperlayer()
        desktopLayer = nil
        desktopImageLayer?.removeFromSuperlayer()
        desktopImageLayer = nil
        rootLayer.removeFromSuperlayer()
    }

    private static func loadImage(_ path: String) -> CGImage? {
        let url = URL(fileURLWithPath: path)
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(source, 0, nil)
    }

    private static func systemFallbackImage() -> CGImage? {
        let directories = [
            URL(fileURLWithPath: "/System/Library/Desktop Pictures", isDirectory: true),
            URL(fileURLWithPath: "/System/Library/CoreServices", isDirectory: true)
        ]
        for directory in directories {
            let candidates = (try? FileManager.default.contentsOfDirectory(
                at: directory, includingPropertiesForKeys: nil, options: .skipsHiddenFiles
            )) ?? []
            for candidate in candidates.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
                if let image = loadImage(candidate.path) { return image }
            }
        }
        return nil
    }

    private static func solidImage() -> CGImage? {
        guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(
                data: nil,
                width: 2,
                height: 2,
                bitsPerComponent: 8,
                bytesPerRow: 8,
                space: colorSpace,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
              ) else { return nil }
        context.setFillColor(NSColor.black.cgColor)
        context.fill(CGRect(x: 0, y: 0, width: 2, height: 2))
        return context.makeImage()
    }

    private static func makeStillSampleBuffer(from image: CGImage) -> CMSampleBuffer? {
        let attributes: [CFString: Any] = [
            kCVPixelBufferIOSurfacePropertiesKey: [:],
            kCVPixelBufferCGImageCompatibilityKey: true,
            kCVPixelBufferCGBitmapContextCompatibilityKey: true
        ]
        var pixelBuffer: CVPixelBuffer?
        guard CVPixelBufferCreate(
            kCFAllocatorDefault,
            image.width,
            image.height,
            kCVPixelFormatType_32BGRA,
            attributes as CFDictionary,
            &pixelBuffer
        ) == kCVReturnSuccess, let pixelBuffer else { return nil }
        CVPixelBufferLockBaseAddress(pixelBuffer, [])
        guard let baseAddress = CVPixelBufferGetBaseAddress(pixelBuffer),
              let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(
                data: baseAddress,
                width: image.width,
                height: image.height,
                bitsPerComponent: 8,
                bytesPerRow: CVPixelBufferGetBytesPerRow(pixelBuffer),
                space: colorSpace,
                bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
              ) else {
            CVPixelBufferUnlockBaseAddress(pixelBuffer, [])
            return nil
        }
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        CVPixelBufferUnlockBaseAddress(pixelBuffer, [])
        var formatDescription: CMVideoFormatDescription?
        guard CMVideoFormatDescriptionCreateForImageBuffer(
            allocator: kCFAllocatorDefault,
            imageBuffer: pixelBuffer,
            formatDescriptionOut: &formatDescription
        ) == noErr, let formatDescription else { return nil }
        var timing = CMSampleTimingInfo(
            duration: .invalid,
            presentationTimeStamp: .zero,
            decodeTimeStamp: .invalid
        )
        var sampleBuffer: CMSampleBuffer?
        guard CMSampleBufferCreateReadyWithImageBuffer(
            allocator: kCFAllocatorDefault,
            imageBuffer: pixelBuffer,
            formatDescription: formatDescription,
            sampleTiming: &timing,
            sampleBufferOut: &sampleBuffer
        ) == noErr else { return nil }
        return sampleBuffer
    }

    private static func setDisplayImmediately(_ sampleBuffer: CMSampleBuffer) {
        guard let attachments = CMSampleBufferGetSampleAttachmentsArray(
            sampleBuffer, createIfNecessary: true
        ) else { return }
        for index in 0 ..< CFArrayGetCount(attachments) {
            let dictionary = unsafeBitCast(
                CFArrayGetValueAtIndex(attachments, index), to: CFMutableDictionary.self)
            CFDictionarySetValue(
                dictionary,
                Unmanaged.passUnretained(kCMSampleAttachmentKey_DisplayImmediately).toOpaque(),
                Unmanaged.passUnretained(kCFBooleanTrue).toOpaque()
            )
        }
    }
}
