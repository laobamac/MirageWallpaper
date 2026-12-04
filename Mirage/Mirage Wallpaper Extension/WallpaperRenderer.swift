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

private enum MirageHostApplication {
    static var contentsURL: URL {
        Bundle.main.bundleURL.appendingPathComponent("Contents", isDirectory: true)
    }

    static var sceneLibraryURL: URL {
        contentsURL.appendingPathComponent("Frameworks/libMirageSceneSaver.dylib")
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
    private let configuration: MirageLockDisplayConfiguration
    private let renderSize: CGSize
    private var player: AVQueuePlayer?
    private var looper: AVPlayerLooper?
    private var memoryAssetLoader: MirageMemoryVideoAssetLoader?
    private var playerLayer: AVPlayerLayer?
    private var videoLayout: WallpaperVideoLayout?
    private var desktopLayer: AVSampleBufferDisplayLayer?
    private var desktopFallbackPath: String?
    private var readyObservation: NSKeyValueObservation?
    private var videoLoadTask: Task<Void, Never>?
    private var videoLoadID = UUID()
    private var videoReady = false
    private var sceneReady = false
    private var isPaused = false
    private var hasStartedRendering = false
    private var needsWakeRecovery = false

    func matches(_ value: MirageLockDisplayConfiguration, enabled: Bool) -> Bool {
        dynamicEnabled == enabled && configuration.renderIdentity == value.renderIdentity
    }
    private var isLocked: Bool
    private var holdsLockPreview = false
    private let dynamicEnabled: Bool
    private let isVideo: Bool
    private var sceneLibrary: MirageSceneLibrary?
    private var sceneEngine: UnsafeMutableRawPointer?
    private var sceneStart: DispatchWorkItem?
    private var sceneFrameSignal: FrameSignal?
    private let onStateChange: (String?) -> Void

    init(rootLayer: CALayer, size: CGSize, scale: CGFloat,
         configuration: MirageLockDisplayConfiguration, locked: Bool,
         dynamicEnabled: Bool, holdsLockPreview: Bool = false, prepareImmediately: Bool = true,
         replacing previous: MirageLockRenderer? = nil, instanceID: UUID = UUID(),
         onStateChange: @escaping (String?) -> Void = { _ in }) {
        let contentLayer = CALayer()
        self.rootLayer = contentLayer
        self.instanceID = instanceID
        if locked && dynamicEnabled {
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
        lockPreviewLayer.backgroundColor = NSColor.black.cgColor
        lockPreviewLayer.zPosition = 1_000_001
        contentLayer.addSublayer(lockPreviewLayer)
        updateLockPreview(configuration)
        updateDesktopFallback(path: configuration.desktopFallbackPath)
        updateLayerVisibility()
        if dynamicEnabled && prepareImmediately && !holdsLockPreview { startRendering() }
        setLocked(locked, holdsLockPreview: holdsLockPreview)
    }

    private func detachVisiblePredecessor() -> MirageLockRenderer {
        if let previous = previousRenderer {
            previousRenderer = nil
            stop()
            return previous.detachVisiblePredecessor()
        }
        pause()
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
        guard !hasStartedRendering, dynamicEnabled else { return }
        hasStartedRendering = true
        switch configuration.kind {
        case "video": loadVideo(configuration)
        case "scene":
            let work = DispatchWorkItem { [weak self] in
                guard let self else { return }
                self.sceneStart = nil
                self.loadScene(self.configuration, size: self.renderSize)
            }
            sceneStart = work
            DispatchQueue.main.async(execute: work)
        default: break
        }
    }

    private func loadVideo(_ configuration: MirageLockDisplayConfiguration) {
        videoLoadTask?.cancel()
        let loadID = UUID()
        videoLoadID = loadID
        let entryURL = URL(fileURLWithPath: configuration.entryPath)
        let loadFromMemory = configuration.loadFromMemory ?? false
        let fillMode = configuration.fillMode
        videoLoadTask = Task { [weak self] in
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
                self?.reportFailure("Video asset is not playable: \(entryURL.lastPathComponent)")
                return
            }
            for track in tracks {
                guard let decodable = try? await track.load(.isDecodable), decodable else {
                    NSLog("[MirageLock] video track is not decodable: %@", entryURL.path)
                    guard !Task.isCancelled else { return }
                    self?.reportFailure("Video track is not decodable: \(entryURL.lastPathComponent)")
                    return
                }
            }
            guard !Task.isCancelled else { return }
            let item = AVPlayerItem(asset: asset)
            let colored = await withCheckedContinuation { continuation in
                WallpaperVideoColor.apply(configuration.colorAdjustment ?? .init(), to: item, hdr: tracks.contains { $0.hasMediaCharacteristic(.containsHDRVideo) }) {
                    continuation.resume(returning: $0)
                }
            }
            guard !Task.isCancelled else { return }
            guard colored else {
                self?.reportFailure("Video color composition failed")
                return
            }
            await MainActor.run {
                guard let self, self.videoLoadID == loadID else { return }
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
                let ready: @MainActor @Sendable () -> Void = { [signal = FrameSignal(renderer: self)] in
                    guard let renderer = signal.renderer, renderer.videoLoadID == loadID else { return }
                    renderer.videoDidBecomeReady()
                }
                self.readyObservation = layer.observe(\.isReadyForDisplay, options: [.initial, .new]) { layer, _ in
                    if layer.isReadyForDisplay { DispatchQueue.main.async(execute: ready) }
                }
                if !self.isPaused { player.playImmediately(atRate: configuration.playbackSpeed) }
            }
        }
    }

    private func videoDidBecomeReady() {
        guard !videoReady else { return }
        videoReady = true
        sceneReady = false
        updateLayerVisibility()
        finishReplacement()
        onStateChange(nil)
    }

    private func loadScene(_ configuration: MirageLockDisplayConfiguration, size: CGSize) {
        let assetsURL = MirageHostApplication.assetsURL
        guard FileManager.default.fileExists(atPath: assetsURL.path),
              let library = MirageSceneLibrary() else {
            NSLog("[MirageLock] scene runtime unavailable")
            reportFailure("Scene runtime is unavailable")
            return
        }
        let icdURL = MirageHostApplication.vulkanICDURL
        guard FileManager.default.fileExists(atPath: icdURL.path) else {
            NSLog("[MirageLock] scene Vulkan ICD unavailable")
            reportFailure("Scene Vulkan ICD is unavailable")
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
              let json = String(data: data, encoding: .utf8) else { return }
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
            reportFailure("Scene engine creation failed")
            return
        }
        sceneLibrary = library
        sceneEngine = engine
        library.setPaused(engine, isPaused ? 1 : 0)
        let signal = FrameSignal(renderer: self)
        sceneFrameSignal = signal
        let callbackPointer = Unmanaged.passUnretained(signal).toOpaque()
        library.setFirstFrame(engine, Self.firstFrameCallback, callbackPointer)
    }

    private func reportFailure(_ message: String) {
        DispatchQueue.main.async { [weak self] in self?.onStateChange(message) }
    }

    func pause() {
        isPaused = true
        player?.pause()
        if let sceneEngine { sceneLibrary?.setPaused(sceneEngine, 1) }
    }

    func prepareForSleep() {
        needsWakeRecovery = true
        pause()
        updateLayerVisibility()
    }

    func resume() {
        isPaused = false
        player?.playImmediately(atRate: configuration.playbackSpeed)
        if let sceneEngine { sceneLibrary?.setPaused(sceneEngine, 0) }
    }

    func setLocked(_ locked: Bool, holdsLockPreview: Bool = false) {
        isLocked = locked && dynamicEnabled
        self.holdsLockPreview = holdsLockPreview && dynamicEnabled
        if isLocked {
            if !needsWakeRecovery {
                startRendering()
                resume()
            }
        } else {
            pause()
            finishReplacement()
            if !self.holdsLockPreview && desktopLayer == nil {
                enqueueDesktopFallback(force: false)
            }
        }
        updateLayerVisibility()
    }

    private func updateLayerVisibility() {
        let dynamicReady = !needsWakeRecovery && (isVideo ? videoReady : sceneReady)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        desktopLayer?.opacity = isLocked || holdsLockPreview ? 0 : 1
        lockPreviewLayer.opacity = (holdsLockPreview || isLocked) && !dynamicReady ? 1 : 0
        CATransaction.commit()
        CATransaction.flush()
    }

    func updateLockPreview(_ entry: MirageLockDisplayConfiguration) {
        guard lockPreviewLayer.contents == nil || lockPreviewPath != entry.renderedPreviewPath,
              let image = MirageSnapshotProvider.previewImage(for: entry) else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        lockPreviewLayer.contents = image
        CATransaction.commit()
        lockPreviewPath = entry.renderedPreviewPath
    }

    func updateDesktopFallback(path: String?) {
        guard desktopFallbackPath != path || desktopLayer == nil else { return }
        desktopFallbackPath = path
        guard !isLocked, !holdsLockPreview else {
            desktopLayer?.removeFromSuperlayer()
            desktopLayer = nil
            return
        }
        enqueueDesktopFallback(force: false)
    }

    private func enqueueDesktopFallback(force: Bool) {
        let image = desktopFallbackPath.flatMap(Self.loadImage) ?? Self.systemFallbackImage() ?? Self.solidImage()
        guard let image, let sample = Self.makeStillSampleBuffer(from: image) else { return }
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
        guard needsWakeRecovery else { return false }
        needsWakeRecovery = false
        if !isLocked && !holdsLockPreview {
            enqueueDesktopFallback(force: true)
        } else if let desktopLayer {
            desktopLayer.removeFromSuperlayer()
            self.desktopLayer = nil
        }
        if hasStartedRendering {
            if isVideo {
                resetVideoResources()
            } else {
                resetSceneResources()
            }
            hasStartedRendering = false
        }
        setLocked(isLocked, holdsLockPreview: holdsLockPreview)
        return true
    }

    private func resetVideoResources() {
        videoLoadID = UUID()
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
        videoReady = false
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
        sceneReady = false
    }

    private static let firstFrameCallback: MirageSceneLibrary.FirstFrameCallback = { pointer in
        guard let pointer else { return }
        let signal = Unmanaged<FrameSignal>.fromOpaque(pointer).takeUnretainedValue()
        DispatchQueue.main.async {
            guard let renderer = signal.renderer, renderer.sceneFrameSignal === signal else { return }
            renderer.sceneReady = true
            renderer.updateLayerVisibility()
            renderer.finishReplacement()
            renderer.onStateChange(nil)
        }
    }

    func stop() {
        previousRenderer?.stop()
        previousRenderer = nil
        resetVideoResources()
        resetSceneResources()
        desktopLayer?.sampleBufferRenderer.flush()
        desktopLayer?.removeFromSuperlayer()
        desktopLayer = nil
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
