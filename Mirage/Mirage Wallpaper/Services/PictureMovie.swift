//
//  PictureMovie.swift
//  Mirage Wallpaper
//
//  Created by Codex on 2026/12/27.
//  Copyright © 2026 王孝慈. All rights reserved.
//

import AVFoundation
import ImageIO

enum PictureMovie {
    static func frameSize(_ size: CGSize) -> CGSize {
        let scale = min(1, 4096 / max(size.width, size.height))
        func even(_ value: CGFloat) -> CGFloat { max(16, (value * scale / 2).rounded() * 2) }
        return CGSize(width: even(size.width), height: even(size.height))
    }

    static func write(source url: URL, to output: URL, size: CGSize, fps: Int = 30,
                      duration: Double = 1, animated: Bool = false, highQuality: Bool = true,
                      fill: String = "cover", position: WallpaperPosition = .center,
                      adjustment: WallpaperColorAdjustment = .init(),
                      check: () throws -> Void = {}, progress: (Int, Int) -> Void = { _, _ in }) throws {
        try check()
        let invalid = WallpaperBakeError.code("decode_failed")
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let dimensions = WallpaperPicture.dimensions(source) else { throw invalid }
        let count = animated ? CGImageSourceGetCount(source) : Int((duration * Double(fps)).rounded())
        guard count > 0 else { throw invalid }
        let writer = try AVAssetWriter(outputURL: output, fileType: .mp4)
        let codecError = WallpaperBakeError.code("encoder_unavailable")
        let bitrate = min(80_000_000, max(2_000_000, Int(size.width * size.height * CGFloat(fps) * (highQuality ? 0.16 : 0.09))))
        let settings: [String: Any] = [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: Int(size.width), AVVideoHeightKey: Int(size.height),
            AVVideoCompressionPropertiesKey: [
                AVVideoAverageBitRateKey: bitrate,
                AVVideoAllowFrameReorderingKey: false,
                AVVideoExpectedSourceFrameRateKey: fps
            ] as [String: Any]
        ]
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
        if animated { input.mediaTimeScale = 60_000 }
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferWidthKey as String: Int(size.width),
            kCVPixelBufferHeightKey as String: Int(size.height),
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferCGBitmapContextCompatibilityKey as String: true
        ])
        guard writer.canAdd(input) else { throw codecError }
        writer.add(input)
        guard writer.startWriting() else { throw writer.error ?? codecError }
        defer { if writer.status == .writing { writer.cancelWriting() } }
        writer.startSession(atSourceTime: .zero)
        guard let pool = adaptor.pixelBufferPool else { throw codecError }
        let rect = CGRect(origin: .zero, size: size)
        let placement = WallpaperLayout(source: dimensions, bounds: rect, fillMode: fill, position: position)
        let maxPixel = min(8192, Int(ceil(max(placement.frame.width, placement.frame.height))))
        func buffer(_ image: CGImage?) throws -> CVPixelBuffer {
            var raw: CVPixelBuffer?
            guard let image, CVPixelBufferPoolCreatePixelBuffer(nil, pool, &raw) == kCVReturnSuccess,
                  let raw, CVPixelBufferLockBaseAddress(raw, []) == kCVReturnSuccess else { throw invalid }
            defer { CVPixelBufferUnlockBaseAddress(raw, []) }
            guard let context = CGContext(data: CVPixelBufferGetBaseAddress(raw),
                width: Int(size.width), height: Int(size.height), bitsPerComponent: 8,
                bytesPerRow: CVPixelBufferGetBytesPerRow(raw), space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.noneSkipFirst.rawValue)
            else { throw invalid }
            context.setFillColor(gray: 0, alpha: 1)
            context.fill(rect)
            context.interpolationQuality = .high
            context.draw(image, in: placement.frame)
            return raw
        }
        let still = animated ? nil : try buffer(WallpaperPicture.load(url, adjustment: adjustment, maxPixel: maxPixel))
        var time = CMTime.zero
        for index in 0..<count {
            try check()
            let deadline = ProcessInfo.processInfo.systemUptime + 30
            while !input.isReadyForMoreMediaData {
                try check()
                guard writer.status == .writing, ProcessInfo.processInfo.systemUptime < deadline else {
                    throw writer.error ?? codecError
                }
                Thread.sleep(forTimeInterval: 0.005)
            }
            try autoreleasepool {
                let pixels = try still ?? buffer(WallpaperPicture.decode(source, maxPixel: maxPixel, frame: index))
                if animated {
                    let metadata = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any]
                    let gif = metadata?[kCGImagePropertyGIFDictionary] as? [CFString: Any]
                    let png = metadata?[kCGImagePropertyPNGDictionary] as? [CFString: Any]
                    let webp = metadata?[kCGImagePropertyWebPDictionary] as? [CFString: Any]
                    let gifDelay = gif?[kCGImagePropertyGIFUnclampedDelayTime] ?? gif?[kCGImagePropertyGIFDelayTime]
                    let pngDelay = png?[kCGImagePropertyAPNGUnclampedDelayTime] ?? png?[kCGImagePropertyAPNGDelayTime]
                    let webpDelay = webp?[kCGImagePropertyWebPUnclampedDelayTime] ?? webp?[kCGImagePropertyWebPDelayTime]
                    let delay = ((gifDelay ?? pngDelay ?? webpDelay) as? NSNumber)?.doubleValue ?? 0.1
                    let interval = CMTime(seconds: delay.isFinite && delay > 0 ? max(0.01, delay) : 0.1,
                                          preferredTimescale: input.mediaTimeScale)
                    let timing = CMSampleTimingInfo(duration: interval, presentationTimeStamp: time, decodeTimeStamp: .invalid)
                    let format = try CMVideoFormatDescription(imageBuffer: pixels)
                    let sample = try CMSampleBuffer(imageBuffer: pixels, formatDescription: format, sampleTiming: timing)
                    guard input.append(sample) else { throw writer.error ?? codecError }
                    time = time + interval
                } else {
                    guard adaptor.append(pixels, withPresentationTime: time) else { throw writer.error ?? codecError }
                    time = CMTime(value: Int64(index + 1), timescale: Int32(fps))
                }
            }
            if index % 10 == 0 || index + 1 == count { progress(index + 1, count) }
        }
        writer.endSession(atSourceTime: time)
        input.markAsFinished()
        let done = DispatchSemaphore(value: 0)
        writer.finishWriting { done.signal() }
        guard done.wait(timeout: .now() + 60) == .success, writer.status == .completed else {
            throw writer.error ?? codecError
        }
        try check()
    }
}
