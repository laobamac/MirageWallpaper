//
//  PictureImportBatch.swift
//  Mirage Wallpaper
//
//  Created by Codex on 2026/12/29.
//  Copyright © 2026 王孝慈. All rights reserved.
//

import AppKit
import CryptoKit
import ImageIO
import UniformTypeIdentifiers

final class PictureImportBatch {
    enum Conflict {
        case duplicate, name, similar

        var title: String {
            switch self {
            case .duplicate: return L("检测到重复图片")
            case .name: return L("已有同名图片")
            case .similar: return L("检测到相似图片")
            }
        }
    }

    enum Action { case keep, replace, skip }
    struct Decision {
        let action: Action
        var remember = false
    }

    struct Prompt {
        let conflict: Conflict
        let existing: URL
        let incoming: URL
        let before: CGImage?
        let after: CGImage
        let multiple: Bool

        @MainActor func present() -> Decision {
            let alert = NSAlert()
            alert.messageText = conflict.title
            alert.informativeText = L("已有项目：%@\n导入文件：%@\n覆盖会替换已有项目的图片并保留其设置。",
                                      existing.lastPathComponent, incoming.lastPathComponent)
            let row = NSStackView()
            row.orientation = .horizontal
            row.spacing = 12
            for image in [before, after] {
                let view = NSImageView(frame: .zero)
                view.imageScaling = .scaleProportionallyUpOrDown
                view.image = image.map { NSImage(cgImage: $0, size: .zero) }
                view.widthAnchor.constraint(equalToConstant: 128).isActive = true
                view.heightAnchor.constraint(equalToConstant: 104).isActive = true
                row.addArrangedSubview(view)
            }
            row.frame = NSRect(x: 0, y: 0, width: 268, height: 104)
            alert.accessoryView = row
            alert.addButton(withTitle: L("跳过导入")).keyEquivalent = "\r"
            alert.addButton(withTitle: L("保留两份"))
            let overwrite = alert.addButton(withTitle: L("覆盖已有"))
            overwrite.hasDestructiveAction = true
            alert.showsSuppressionButton = multiple && conflict != .similar
            alert.suppressionButton?.title = L("对本次导入中的同类冲突应用此操作")
            let response = alert.runModal()
            let action: Action = response == .alertThirdButtonReturn ? .replace :
                (response == .alertSecondButtonReturn ? .keep : .skip)
            return Decision(action: action, remember: alert.showsSuppressionButton && alert.suppressionButton?.state == .on)
        }
    }

    private struct Fingerprint: Codable {
        let version: String
        let digest: Data
        let sample: Data?
        let aspect: Double

        func difference(from other: Self) -> Int? {
            guard abs(aspect / other.aspect - 1) < 0.01, let sample, let candidate = other.sample,
                  sample.count == 32 * 32 * 4, sample.count == candidate.count else { return nil }
            var error = 0
            for i in sample.indices {
                let delta = Int(sample[i]) - Int(candidate[i])
                error += delta * delta
                if error > 16 * sample.count { return nil }
            }
            return error
        }
    }

    struct Entry {
        let directory: URL
        let original: URL
        let manifest: [String: Any]
        let identity: String
        let version: String
        private let fileVersions: [String: String]

        init?(_ directory: URL) {
            let fm = FileManager.default
            guard let identity = WallpaperLibrary.projectIdentity(at: directory),
                  let names = try? fm.contentsOfDirectory(atPath: directory.path),
                  let original = names.first(where: { $0.hasPrefix("original.") }),
                  let data = try? Data(contentsOf: directory.appending(path: "project.json")),
                  let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  Set(object.keys).isSubset(of: ["file", "title", "type", "preview", "tags"]),
                  let preview = object["preview"] as? String,
                  preview == "preview.jpg" || (preview.hasPrefix("preview-") && preview.hasSuffix(".jpg")),
                  let type = object["type"] as? String, type == "image" || type == "video" else { return nil }
            let file = type == "image" ? original : "animation.mp4"
            let expected: Set<String> = ["project.json", original, preview, file]
            guard object["file"] as? String == file, Set(names).subtracting([".DS_Store"]) == expected else { return nil }
            var versions = [String: String]()
            for name in expected {
                guard let value = PictureImportBatch.version(directory.appending(path: name)) else { return nil }
                versions[name] = value
            }
            guard let version = versions[original] else { return nil }
            self.fileVersions = versions
            self.directory = directory
            self.original = directory.appending(path: original)
            self.manifest = object
            self.identity = identity
            self.version = version
        }

        func validate() throws {
            guard let current = Entry(directory), current.identity == identity, current.fileVersions == fileVersions else {
                throw WPImportError.batch(L("壁纸已更改或不可用，请刷新后重试。"))
            }
        }
    }

    enum Destination { case create, replace(Entry), skip }

    private let multiple: Bool
    private let decide: (Prompt) -> Decision
    private var decisions = [Conflict: Action]()
    private var root: URL?
    private var entries = [String: Entry]()
    private var fingerprints = [String: Fingerprint]()
    private var matchesByDigest = [Data: Set<String>]()
    private var current: Fingerprint?
    private(set) var replaced = [String: WEWallpaper]()
    private let indexURL = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        .appending(path: "Mirage/picture-index-v1.plist")

    init(multiple: Bool, decide: @escaping (Prompt) -> Decision) {
        self.multiple = multiple
        self.decide = decide
    }

    private static func version(_ url: URL) -> String? {
        var info = stat()
        guard lstat(url.path, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { return nil }
        return "\(info.st_dev):\(info.st_ino):\(info.st_size):\(info.st_mtimespec.tv_sec):\(info.st_mtimespec.tv_nsec):\(info.st_ctimespec.tv_sec):\(info.st_ctimespec.tv_nsec)"
    }

    private static func pixels(_ image: CGImage, width: Int, height: Int) -> Data? {
        var data = Data(count: width * height * 4)
        let ok = data.withUnsafeMutableBytes { bytes in
            guard let context = CGContext(data: bytes.baseAddress, width: width, height: height,
                                          bitsPerComponent: 8, bytesPerRow: width * 4,
                                          space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            context.interpolationQuality = .high
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        return ok ? data : nil
    }

    private static func fingerprint(_ url: URL, animated: Bool) throws -> Fingerprint {
        guard let version = version(url), let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let size = WallpaperPicture.dimensions(source) else { throw WPImportError.invalidImage }
        guard let type = CGImageSourceGetType(source) as String?,
              let actual = UTType(type),
              WallpaperLibrary.pictureTypes.contains(where: { actual.conforms(to: $0) }),
              WallpaperLibrary.isAnimatedPicture(source, type: actual) == animated else {
            throw WPImportError.invalidImage
        }
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hash = SHA256()
        while let chunk = try handle.read(upToCount: 1024 * 1024), !chunk.isEmpty { hash.update(data: chunk) }
        let sample = animated ? nil : WallpaperPicture.decode(source, maxPixel: 64)
            .flatMap { pixels($0, width: 32, height: 32) }
        return Fingerprint(version: version, digest: Data(hash.finalize()), sample: sample,
                           aspect: size.width / size.height)
    }

    private static func pixelDigest(_ url: URL) -> Data? {
        autoreleasepool {
            guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
                  let size = WallpaperPicture.dimensions(source), size.width * size.height <= 24_000_000,
                  let image = WallpaperPicture.decode(source, maxPixel: Int(max(size.width, size.height))),
                  image.width == Int(size.width), image.height == Int(size.height),
                  let data = pixels(image, width: image.width, height: image.height) else { return nil }
            return Data(SHA256.hash(data: data))
        }
    }

    private func load(_ directory: URL) throws {
        guard root != directory else { return }
        let urls = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil,
                                                               options: [.skipsHiddenFiles])
        let cached = (try? PropertyListDecoder().decode([String: Fingerprint].self,
                                                        from: Data(contentsOf: indexURL))) ?? [:]
        entries.removeAll()
        fingerprints.removeAll()
        matchesByDigest.removeAll()
        for url in urls {
            autoreleasepool {
                guard let entry = Entry(url) else { return }
                if let known = cached[url.path], known.version == entry.version {
                    fingerprints[url.path] = known
                } else {
                    fingerprints[url.path] = try? Self.fingerprint(entry.original, animated: entry.manifest["type"] as? String == "video")
                }
                if let fingerprint = fingerprints[url.path] {
                    entries[url.path] = entry
                    matchesByDigest[fingerprint.digest, default: []].insert(url.path)
                }
            }
        }
        root = directory
    }

    private func match(for incoming: Fingerprint, copy: URL, sameName: String, animated: Bool) -> (Entry, Conflict)? {
        let exact = matchesByDigest[incoming.digest] ?? []
        if let path = exact.contains(sameName) ? sameName : exact.min(), let entry = entries[path] {
            return (entry, .duplicate)
        }
        let named = entries[sameName] ?? (FileManager.default.fileExists(atPath: sameName) ? entries.values.first {
            $0.directory.path.caseInsensitiveCompare(sameName) == .orderedSame
        } : nil)
        var similar: Entry?
        if !animated {
            let matches = fingerprints.compactMap { path, stored -> (String, Int)? in
                guard let score = stored.difference(from: incoming) else { return nil }
                return (path, score)
            }.sorted {
                if $0.1 != $1.1 { return $0.1 < $1.1 }
                if ($0.0 == sameName) != ($1.0 == sameName) { return $0.0 == sameName }
                return $0.0 < $1.0
            }
            if let first = matches.first {
                similar = entries[first.0]
                let size = WallpaperPicture.dimensions(at: copy)
                lazy var digest = Self.pixelDigest(copy)
                for (path, _) in matches {
                    guard let entry = entries[path], size == WallpaperPicture.dimensions(at: entry.original),
                          let digest, digest == Self.pixelDigest(entry.original) else { continue }
                    return (entry, .duplicate)
                }
            }
        }
        if let named, (named.manifest["type"] as? String == "video") == animated { return (named, .name) }
        if let similar { return (similar, .similar) }
        return nil
    }

    func destination(for url: URL, copy: URL, preview: CGImage, animated: Bool,
                     directory: URL, name: String) throws -> Destination {
        try load(directory)
        let incoming = try Self.fingerprint(copy, animated: animated)
        current = incoming
        guard let (entry, conflict) = match(for: incoming, copy: copy,
                                           sameName: directory.appending(path: name).path, animated: animated)
        else { return .create }
        try entry.validate()
        let action: Action
        if let remembered = decisions[conflict] {
            action = remembered
        } else {
            let before = CGImageSourceCreateWithURL(entry.original as CFURL, nil)
                .flatMap { WallpaperPicture.decode($0, maxPixel: 320) }
            let decision = decide(Prompt(conflict: conflict, existing: entry.directory, incoming: url,
                                         before: before, after: preview, multiple: multiple))
            action = decision.action
            if decision.remember && conflict != .similar { decisions[conflict] = action }
        }
        switch action {
        case .keep: return .create
        case .skip: return .skip
        case .replace: return .replace(entry)
        }
    }

    func committed(_ directory: URL, replacing: Bool) {
        if let entry = Entry(directory), let current {
            entries[directory.path] = entry
            if let previous = fingerprints[directory.path] { matchesByDigest[previous.digest]?.remove(directory.path) }
            matchesByDigest[current.digest, default: []].insert(directory.path)
            fingerprints[directory.path] = Fingerprint(version: entry.version, digest: current.digest,
                                                       sample: current.sample, aspect: current.aspect)
        }
        if replacing {
            let wallpaper = WEWallpaper.load(from: directory)
            replaced[wallpaper.id] = wallpaper
        }
    }

    func saveIndex() {
        guard root != nil else { return }
        try? FileManager.default.createDirectory(at: indexURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? PropertyListEncoder().encode(fingerprints).write(to: indexURL, options: .atomic)
    }
}
