//
//  WallpaperPicture.swift
//  Mirage Wallpaper
//
//  Created by Codex on 2026/12/27.
//  Copyright © 2026 王孝慈. All rights reserved.
//

import AppKit
import ImageIO
import CoreImage

enum WallpaperPicture {
    private static let context = CIContext(options: [
        .workingColorSpace: CGColorSpace(name: CGColorSpace.extendedSRGB)!,
        .workingFormat: CIFormat.RGBAh, .cacheIntermediates: false
    ])

    static func backdrop(_ image: CGImage) -> CGImage? {
        let scale = min(1, 640 / CGFloat(image.height))
        let small = CIImage(cgImage: image).transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        let blurred = small.clampedToExtent().applyingGaussianBlur(sigma: max(1, small.extent.width * 0.055))
        return context.createCGImage(blurred, from: small.extent)
    }

    static func dimensions(at url: URL) -> CGSize? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        return dimensions(source)
    }

    static func dimensions(_ source: CGImageSource) -> CGSize? {
        guard CGImageSourceGetCount(source) > 0,
              let values = CGImageSourceCopyPropertiesAtIndex(source, CGImageSourceGetPrimaryImageIndex(source), nil)
                as? [CFString: Any],
              let width = values[kCGImagePropertyPixelWidth] as? Int,
              let height = values[kCGImagePropertyPixelHeight] as? Int, width > 0, height > 0 else { return nil }
        let rotated = (5...8).contains(values[kCGImagePropertyOrientation] as? Int ?? 1)
        return rotated ? CGSize(width: height, height: width) : CGSize(width: width, height: height)
    }

    static func decode(_ source: CGImageSource, maxPixel: Int, frame: Int? = nil) -> CGImage? {
        guard CGImageSourceGetCount(source) > 0 else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixel
        ]
        let index = frame ?? CGImageSourceGetPrimaryImageIndex(source)
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, index, options as CFDictionary),
              CGImageSourceGetStatusAtIndex(source, index) == .statusComplete else { return nil }
        return image
    }

    static func load(_ url: URL, adjustment: WallpaperColorAdjustment, maxPixel: Int = 8192) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let image = decode(source, maxPixel: maxPixel) else { return nil }
        if adjustment.isIdentity { return image }
        let result = WallpaperVideoColor.adjusted(CIImage(cgImage: image), value: adjustment.normalized, hdr: false)
        return context.createCGImage(result, from: result.extent)
    }
}

final class WallpaperPictureLayer {
    let layer = CALayer()
    private let image: CGImage
    private let picture = CALayer()
    private let backdrop = CALayer()
    private let blurPortraitImages: Bool
    let mode: String
    let position: WallpaperPosition
    let size: CGSize

    init(_ image: CGImage, in root: CALayer, fillMode: String, position: WallpaperPosition,
         blurPortraitImages: Bool = false) {
        self.image = image
        self.blurPortraitImages = blurPortraitImages
        self.mode = fillMode
        self.position = position
        size = CGSize(width: image.width, height: image.height)
        layer.masksToBounds = true
        layer.addSublayer(backdrop)
        layer.addSublayer(picture)
        picture.contents = image
        picture.backgroundColor = CGColor(gray: 0, alpha: 1)
        layer.backgroundColor = CGColor(gray: 0, alpha: 1)
        root.addSublayer(layer)
        update(in: root)
    }

    func update(in root: CALayer) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.frame = root.bounds
        picture.frame = WallpaperLayout(source: size, bounds: layer.bounds, fillMode: mode,
                                        position: position, flipped: root.isGeometryFlipped).frame
        if blurPortraitImages, mode == "contain", size.height > size.width,
           picture.frame.width < layer.bounds.width - 0.5 {
            if backdrop.contents == nil {
                backdrop.contents = WallpaperPicture.backdrop(image)
            }
            backdrop.frame = WallpaperLayout(source: size, bounds: layer.bounds, fillMode: "cover",
                                             position: .center).frame
        } else {
            backdrop.contents = nil
        }
        CATransaction.commit()
    }
}
