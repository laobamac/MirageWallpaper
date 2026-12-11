//
//  MirageWebFrameSession.swift
//  Mirage Wallpaper
//
//  Created by 王孝慈 on 2026/12/12.
//  Copyright © 2026 王孝慈. All rights reserved.
//

import AppKit
import CoreImage
import CoreMedia
import ImageIO
@preconcurrency import ScreenCaptureKit
import UniformTypeIdentifiers

@available(macOS 14.4, *)
@MainActor
final class MirageWebFrameSession: NSObject, SCStreamOutput, SCStreamDelegate {
    private final class RenderWindow: NSWindow {
        override var canBecomeKey: Bool { false }
        override var canBecomeMain: Bool { false }

        override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
            frameRect
        }
    }

    private enum Failure: LocalizedError {
        case sourceUnavailable, pageFailed, frameUnavailable

        var errorDescription: String? {
            switch self {
            case .sourceUnavailable: return "Web wallpaper render window is unavailable"
            case .pageFailed: return "Web wallpaper failed to load"
            case .frameUnavailable: return "Web wallpaper compositor stopped delivering frames"
            }
        }
    }

    private struct PreviewBuffer: @unchecked Sendable {
        let pixelBuffer: CVPixelBuffer
    }

    private var window: RenderWindow?
    private var page: MirageSaverWebSession?
    private var stream: SCStream?
    private var startTask: Task<Void, Never>?
    private var deadline: DispatchWorkItem?
    private var interruption: DispatchWorkItem?
    private var displayObserver: NSObjectProtocol?
    private var generation = UUID()
    private var hasFrame = false
    private var frameHandler: ((CMSampleBuffer) -> Void)?
    private var failureHandler: ((Error) -> Void)?

    func start(configuration: MirageWebWallpaperConfiguration, libraryURL: URL,
               displayID: CGDirectDisplayID, size: CGSize, scale: CGFloat,
               frameHandler: @escaping (CMSampleBuffer) -> Void, failureHandler: @escaping (Error) -> Void) {
        stop()
        self.frameHandler = frameHandler
        self.failureHandler = failureHandler
        let generation = self.generation
        guard size.width.isFinite, size.height.isFinite, size.width >= 1, size.height >= 1,
              scale.isFinite, scale > 0 else {
            fail(Failure.sourceUnavailable)
            return
        }

        _ = NSApplication.shared
        let screen = NSScreen.screens.first {
            ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value == displayID
        }
        let bounds = CGRect(origin: .zero, size: size)
        let window = RenderWindow(contentRect: bounds, styleMask: .borderless, backing: .buffered,
                                  defer: false, screen: screen)
        self.window = window
        window.isReleasedWhenClosed = false
        window.ignoresMouseEvents = true
        window.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
        window.canHide = false
        window.hasShadow = false
        window.backgroundColor = .black
        guard positionWindowOutsideDisplays() else {
            fail(Failure.sourceUnavailable)
            return
        }
        let view = NSView(frame: bounds)
        window.contentView = view
        window.orderFrontRegardless()
        displayObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, !self.positionWindowOutsideDisplays() else { return }
                self.fail(Failure.sourceUnavailable)
            }
        }
        let deadline = DispatchWorkItem { [weak self] in self?.fail(Failure.frameUnavailable) }
        self.deadline = deadline
        DispatchQueue.main.asyncAfter(deadline: .now() + 24, execute: deadline)

        page = MirageSaverWebSession(view: view, libraryURL: libraryURL, configuration: configuration) {
            [weak self] ready in
            DispatchQueue.main.async {
                guard let self, self.generation == generation else { return }
                if ready {
                    self.startStream(size: size, scale: scale, fps: configuration.fps)
                } else {
                    self.fail(Failure.pageFailed)
                }
            }
        }
        if page == nil { fail(Failure.pageFailed) }
    }

    func update(_ configuration: MirageWebWallpaperConfiguration) -> Bool {
        page?.update(configuration) == true
    }

    func stop() {
        generation = UUID()
        hasFrame = false
        frameHandler = nil
        failureHandler = nil
        startTask?.cancel()
        startTask = nil
        deadline?.cancel()
        deadline = nil
        interruption?.cancel()
        interruption = nil
        if let displayObserver { NotificationCenter.default.removeObserver(displayObserver) }
        displayObserver = nil
        if let stream {
            self.stream = nil
            try? stream.removeStreamOutput(self, type: .screen)
            stream.stopCapture { _ in }
        }
        page?.stop()
        page = nil
        window?.close()
        window = nil
    }

    private func positionWindowOutsideDisplays() -> Bool {
        guard let window else { return false }
        let displayBounds = NSScreen.screens.reduce(CGRect.null) { $0.union($1.frame) }
        guard !displayBounds.isNull else { return false }
        window.setFrameOrigin(CGPoint(x: displayBounds.maxX + 128, y: displayBounds.minY))
        return !displayBounds.intersects(window.frame)
    }

    private func startStream(size: CGSize, scale: CGFloat, fps: Int) {
        guard startTask == nil, let window else { return }
        let generation = self.generation
        let windowID = window.windowNumber
        startTask = Task { [weak self] in
            do {
                try await Task.sleep(for: .milliseconds(125))
                let content = try await SCShareableContent.currentProcess
                guard let self, !Task.isCancelled, self.generation == generation else { return }
                guard let source = content.windows.first(where: { Int($0.windowID) == windowID }) else {
                    throw Failure.sourceUnavailable
                }
                let configuration = SCStreamConfiguration()
                let outputScale = min(scale, 8192 / max(size.width, size.height))
                configuration.width = Int(max(1, (size.width * outputScale).rounded()))
                configuration.height = Int(max(1, (size.height * outputScale).rounded()))
                configuration.pixelFormat = kCVPixelFormatType_32BGRA
                configuration.colorSpaceName = CGColorSpace.sRGB
                configuration.minimumFrameInterval = CMTime(value: 1, timescale: Int32(min(60, max(10, fps))))
                configuration.queueDepth = 3
                configuration.showsCursor = false
                configuration.capturesAudio = false
                configuration.includeChildWindows = false
                configuration.ignoreShadowsSingleWindow = true
                configuration.ignoreGlobalClipSingleWindow = true
                let stream = SCStream(filter: SCContentFilter(desktopIndependentWindow: source),
                                      configuration: configuration, delegate: self)
                self.stream = stream
                try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: .main)
                try await stream.startCapture()
                if self.generation != generation {
                    try? await stream.stopCapture()
                }
            } catch {
                guard let self, !Task.isCancelled, self.generation == generation else { return }
                self.fail(error)
            }
        }
    }

    nonisolated func stream(_ stream: SCStream, didOutputSampleBuffer sample: CMSampleBuffer,
                            of type: SCStreamOutputType) {
        guard type == .screen else { return }
        MainActor.assumeIsolated { receive(sample, from: stream) }
    }

    nonisolated func stream(_ stream: SCStream, didStopWithError error: Error) {
        DispatchQueue.main.async { [weak self] in
            guard let self, self.stream === stream else { return }
            self.fail(error)
        }
    }

    private func receive(_ sample: CMSampleBuffer, from stream: SCStream) {
        guard self.stream === stream,
              let attachments = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false)
                as? [[SCStreamFrameInfo: Any]],
              let rawStatus = attachments.first?[.status] as? Int,
              let status = SCFrameStatus(rawValue: rawStatus) else { return }
        switch status {
        case .complete, .started:
            guard sample.isValid, sample.imageBuffer != nil else { return }
            hasFrame = true
            deadline?.cancel()
            deadline = nil
            interruption?.cancel()
            interruption = nil
            frameHandler?(sample)
        case .idle:
            interruption?.cancel()
            interruption = nil
        case .blank, .suspended, .stopped:
            guard hasFrame, interruption == nil else { return }
            let work = DispatchWorkItem { [weak self] in self?.fail(Failure.frameUnavailable) }
            interruption = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 2, execute: work)
        @unknown default:
            break
        }
    }

    private func fail(_ error: Error) {
        let failure = failureHandler
        stop()
        failure?(error)
    }

    static func writePreview(configuration: MirageWebWallpaperConfiguration, libraryURL: URL,
                             displayID: CGDirectDisplayID, size: CGSize, scale: CGFloat, to url: URL) async -> Bool {
        let session = MirageWebFrameSession()
        let buffer: CVPixelBuffer? = await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                guard !Task.isCancelled else { continuation.resume(returning: nil); return }
                var latestBuffer: CVPixelBuffer?
                var settle: DispatchWorkItem?
                @MainActor func finish(_ buffer: CVPixelBuffer?) {
                    settle?.cancel()
                    settle = nil
                    latestBuffer = nil
                    session.stop()
                    continuation.resume(returning: buffer)
                }
                session.start(configuration: configuration, libraryURL: libraryURL, displayID: displayID,
                              size: size, scale: scale, frameHandler: { frame in
                    latestBuffer = frame.imageBuffer
                    guard settle == nil else { return }
                    let work = DispatchWorkItem { finish(latestBuffer) }
                    settle = work
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.25, execute: work)
                }, failureHandler: { _ in finish(nil) })
            }
        } onCancel: {
            DispatchQueue.main.async { session.fail(CancellationError()) }
        }
        guard let buffer, !Task.isCancelled else { return false }
        let preview = PreviewBuffer(pixelBuffer: buffer)
        return await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .utility).async {
                let image = CIImage(cvPixelBuffer: preview.pixelBuffer)
                guard let rgb = CGColorSpace(name: CGColorSpace.sRGB),
                      let cgImage = CIContext(options: [.cacheIntermediates: false])
                        .createCGImage(image, from: image.extent, format: .RGBA8, colorSpace: rgb),
                      let destination = CGImageDestinationCreateWithURL(
                        url as CFURL, UTType.png.identifier as CFString, 1, nil) else {
                    continuation.resume(returning: false)
                    return
                }
                CGImageDestinationAddImage(destination, cgImage, nil)
                continuation.resume(returning: CGImageDestinationFinalize(destination))
            }
        }
    }
}
