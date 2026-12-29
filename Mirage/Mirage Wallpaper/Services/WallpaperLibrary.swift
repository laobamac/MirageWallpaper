//
//  Mirage Wallpaper
//
//  Copyright © 2026 王孝慈. All rights reserved.
//

import AppKit
import AVFoundation
import ImageIO
import UniformTypeIdentifiers
import Foundation

enum WPImportError: LocalizedError, Identifiable {
    case batch(String)
    case invalidImage
    case permissionDenied
    case doesNotContainWallpaper
    case unsupportedType
    case copyFailed(String)
    case unknown

    var id: String { errorDescription ?? "unknown" }

    var errorDescription: String? {
        switch self {
        case .batch(let details): return details
        case .invalidImage: return L("无法读取所选图片")
        case .permissionDenied: return L("没有访问权限")
        case .doesNotContainWallpaper: return L("文件夹内没有壁纸")
        case .unsupportedType: return L("不支持的壁纸类型")
        case .copyFailed(let m): return L("复制失败：%@", m)
        case .unknown: return L("未知错误")
        }
    }

    var recoverySuggestion: String? {
        switch self {
        case .batch, .invalidImage: return nil
        case .permissionDenied: return L("请在“系统设置 - 隐私与安全性”中授予访问权限后重试。")
        case .doesNotContainWallpaper: return L("所选文件夹需包含 project.json，请确认后重试。")
        case .unsupportedType: return L("请选择壁纸项目、图片或 MP4、MOV、M4V 视频。")
        case .copyFailed: return L("请检查磁盘空间与权限后重试。")
        case .unknown: return nil
        }
    }
}

enum WallpaperLibrarySourceRole: String, Hashable {
    case steam
    case customSteam
    case managedWorkshop
    case legacyWorkshop
    case imported
}

struct WallpaperLibrarySource: Identifiable, Hashable {
    let role: WallpaperLibrarySourceRole
    let title: String
    let detail: String
    let url: URL
    let exists: Bool

    var id: String { role.rawValue + ":" + url.standardizedFileURL.path }
}

final class WallpaperLibrary {
    static let shared = WallpaperLibrary()

    private let fm = FileManager.default
    private let additionIndexURL: URL
    private let additionIndexLock = NSLock()
    private var additionIndex: LibraryAdditionIndex

    private struct LibraryAdditionIndex: Codable {
        var version = 1
        var paths: [String: Date] = [:]
        var workshopIDs: [String: Date] = [:]
    }

    private init() {
        let directory = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appending(path: "Mirage")
        additionIndexURL = directory.appending(path: "library-additions.json")
        if let data = try? Data(contentsOf: additionIndexURL),
           let decoded = try? JSONDecoder().decode(LibraryAdditionIndex.self, from: data) {
            additionIndex = decoded
        } else {
            additionIndex = LibraryAdditionIndex()
        }
    }

    /// What a cached preset's resolution depended on, so a cache hit can be
    /// re-checked cheaply. The plain signature covers a wallpaper's *own*
    /// project.json and directory only — installing or deleting the base
    /// wallpaper of a preset changes neither, so without this probe a preset
    /// keeps whatever status it had the first time it was loaded: stuck on
    /// "缺少基础壁纸" after the base arrives, or still shown as playable after
    /// the base is deleted.
    private struct DependencyProbe {
        let dependencyID: String
        /// nil when the dependency could not be resolved at load time.
        let resolvedDirectory: URL?
        /// mtime#size of the resolved base's project.json.
        let resolvedSignature: String?
        /// The base's entry file, which `load` required to exist.
        let resolvedEntryPath: String?
    }

    private struct CachedWallpaper {
        let signature: String
        let wallpaper: WEWallpaper
        let dependencyProbe: DependencyProbe?
    }
    private let loadCacheLock = NSLock()
    private var loadCache: [String: CachedWallpaper] = [:]

    private let workshopKey = "CustomWorkshopDirectory"
    private let importedKey = "CustomImportedDirectory"

    private struct DirectoryMonitor {
        let source: DispatchSourceFileSystemObject
        let descriptor: Int32
    }

    private var directoryMonitors: [DirectoryMonitor] = []
    private var pendingDirectoryChange: DispatchWorkItem?
    private var monitoringCallback: (() -> Void)?

    var defaultSteamWorkshopDirectory: URL {
        fm.homeDirectoryForCurrentUser
            .appending(path: "Library/Application Support/Steam/steamapps/workshop/content/431960")
    }

    var defaultImportedDirectory: URL {
        fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appending(path: "Mirage/Wallpapers")
    }

    var managedWorkshopDirectory: URL {
        let directory = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appending(path: "Mirage/Workshop/content/431960", directoryHint: .isDirectory)
        if !fm.fileExists(atPath: directory.path) {
            try? fm.createDirectory(at: directory, withIntermediateDirectories: true)
        }
        return directory
    }

    var legacyWorkshopDirectories: [URL] {
        let root = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appending(path: "Mirage/steamcmd", directoryHint: .isDirectory)
        return [
            root.appending(path: "home/Library/Application Support/Steam/steamapps/workshop/content/431960", directoryHint: .isDirectory),
            root.appending(path: "steamapps/workshop/content/431960", directoryHint: .isDirectory)
        ]
    }

    var steamWorkshopDirectory: URL {
        if let path = UserDefaults.standard.string(forKey: workshopKey), !path.isEmpty {
            return URL(fileURLWithPath: path)
        }
        return defaultSteamWorkshopDirectory
    }

    var importedDirectory: URL {
        let base: URL
        if let path = UserDefaults.standard.string(forKey: importedKey), !path.isEmpty {
            base = URL(fileURLWithPath: path)
        } else {
            base = defaultImportedDirectory
        }
        if !fm.fileExists(atPath: base.path) {
            try? fm.createDirectory(at: base, withIntermediateDirectories: true)
        }
        return base
    }

    var isWorkshopDirectoryCustomized: Bool {
        !(UserDefaults.standard.string(forKey: workshopKey) ?? "").isEmpty
    }
    var isImportedDirectoryCustomized: Bool {
        !(UserDefaults.standard.string(forKey: importedKey) ?? "").isEmpty
    }

    func setWorkshopDirectory(_ url: URL?) {
        UserDefaults.standard.set(url?.path, forKey: workshopKey)
        restartMonitoringIfNeeded()
        libraryDidChange(at: nil)
    }
    func setImportedDirectory(_ url: URL?) {
        UserDefaults.standard.set(url?.path, forKey: importedKey)
        restartMonitoringIfNeeded()
        libraryDidChange(at: nil)
    }

    var librarySources: [WallpaperLibrarySource] {
        var result: [WallpaperLibrarySource] = []

        func append(_ role: WallpaperLibrarySourceRole, _ title: String, _ detail: String, _ url: URL, always: Bool = false) {
            let normalized = url.standardizedFileURL
            let exists = fm.fileExists(atPath: normalized.path)
            guard always || exists else { return }
            result.append(WallpaperLibrarySource(role: role, title: title, detail: detail, url: normalized, exists: exists))
        }

        if isWorkshopDirectoryCustomized {
            append(.customSteam, L("自定义创意工坊目录"), L("用户选择的 Wallpaper Engine 内容目录"), steamWorkshopDirectory, always: true)
            append(.steam, L("Steam 创意工坊目录"), L("系统 Steam 的默认内容目录"), defaultSteamWorkshopDirectory)
        } else {
            append(.steam, L("Steam 创意工坊目录"), L("系统 Steam 的默认内容目录"), defaultSteamWorkshopDirectory, always: true)
        }

        append(.managedWorkshop, L("Mirage 下载目录"), L("Mirage 从 Steam 创意工坊下载和更新壁纸的位置"), managedWorkshopDirectory, always: true)
        for directory in legacyWorkshopDirectories where containsWorkshopWallpaper(in: directory) {
            append(.legacyWorkshop, L("Mirage 旧版下载目录"), L("尚未迁移的 Mirage 创意工坊壁纸"), directory)
        }
        append(.imported, L("导入壁纸目录"), L("手动导入的项目、图片和视频壁纸"), importedDirectory, always: true)
        return result
    }

    private var scanSources: [WallpaperLibrarySource] {
        var paths = Set<String>()
        return librarySources.filter { source in
            source.exists && paths.insert(source.url.path).inserted
        }
    }

    private var sourceDirectories: [URL] {
        scanSources.map(\.url)
    }

    private func containsWorkshopWallpaper(in directory: URL) -> Bool {
        guard let contents = try? fm.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]) else { return false }
        return contents.contains { url in
            let id = url.lastPathComponent
            guard !id.isEmpty, id.allSatisfy(\.isNumber),
                  (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true else {
                return false
            }
            return fm.fileExists(atPath: url.appending(path: "project.json").path)
        }
    }

    func allWallpaperURLs() -> [URL] {
        var result: [URL] = []
        var seenWorkshopIDs = Set<String>()
        for source in scanSources {
            let dir = source.url
            guard let contents = try? fm.contentsOfDirectory(
                at: dir, includingPropertiesForKeys: [.isDirectoryKey],
                options: [.skipsHiddenFiles]) else { continue }
            for url in contents {
                let isDir = (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
                guard isDir else { continue }
                if fm.fileExists(atPath: url.appending(path: "project.json").path) {
                    let id = url.lastPathComponent
                    if source.role != .imported, !id.isEmpty, id.allSatisfy(\.isNumber) {
                        if source.role == .legacyWorkshop, seenWorkshopIDs.contains(id) { continue }
                        seenWorkshopIDs.insert(id)
                    }
                    result.append(url)
                }
            }
        }
        return result
    }

    func workshopItemDirectory(for workshopId: String) -> URL? {
        workshopItemDirectories(for: workshopId).first
    }

    func workshopItemDirectories(for workshopId: String) -> [URL] {
        sourceDirectories
            .map { $0.appending(path: workshopId) }
            .filter { fm.fileExists(atPath: $0.appending(path: "project.json").path) }
    }

    /// Every installed workshop item keyed by its directory name (the workshop
    /// id). First occurrence wins when the same id exists in multiple sources.
    /// Used to build the installed-state snapshot off the main thread so card
    /// views never touch the filesystem while rendering.
    func allWorkshopIDDirectories() -> [(id: String, url: URL)] {
        var result: [(id: String, url: URL)] = []
        var seen = Set<String>()
        for url in allWallpaperURLs() {
            let id = url.lastPathComponent
            guard seen.insert(id).inserted else { continue }
            result.append((id, url))
        }
        return result
    }

    func loadAll() -> [WEWallpaper] {
        WallpaperViewModel.invalidatePropertyResolutionCache()
        let urls = allWallpaperURLs()
        loadCacheLock.lock()
        let previous = loadCache
        loadCacheLock.unlock()

        var next: [String: CachedWallpaper] = [:]
        next.reserveCapacity(urls.count)
        let wallpapers = urls.map { url -> WEWallpaper in
            let path = url.standardizedFileURL.path
            let projectURL = url.appending(path: "project.json")
            let projectValues = try? projectURL.resourceValues(
                forKeys: [.contentModificationDateKey, .fileSizeKey])
            let directoryValues = try? url.resourceValues(forKeys: [.contentModificationDateKey])
            let signature = "\(projectValues?.contentModificationDate?.timeIntervalSince1970 ?? 0)#\(projectValues?.fileSize ?? 0)#\(directoryValues?.contentModificationDate?.timeIntervalSince1970 ?? 0)"
            if let cached = previous[path], cached.signature == signature,
               isDependencyProbeStillValid(cached.dependencyProbe) {
                next[path] = cached
                return cached.wallpaper
            }
            let wallpaper = WEWallpaper.load(from: url)
            next[path] = CachedWallpaper(signature: signature,
                                        wallpaper: wallpaper,
                                        dependencyProbe: makeDependencyProbe(for: wallpaper))
            return wallpaper
        }

        loadCacheLock.lock()
        loadCache = next
        loadCacheLock.unlock()
        _ = additionDates(for: wallpapers)
        return wallpapers
    }

    func additionDates(for wallpapers: [WEWallpaper]) -> [String: Date] {
        let workshopPrefixes = librarySources.filter { $0.role != .imported }
            .map { $0.url.standardizedFileURL.path }
        additionIndexLock.lock()
        var changed = false
        var result: [String: Date] = [:]
        result.reserveCapacity(wallpapers.count)
        for wallpaper in wallpapers {
            let path = wallpaper.wallpaperDirectory.standardizedFileURL.path
            if let existing = additionIndex.paths[path] {
                result[wallpaper.id] = existing
                continue
            }
            let name = wallpaper.wallpaperDirectory.lastPathComponent
            let isWorkshop = workshopPrefixes.contains { path == $0 || path.hasPrefix($0 + "/") }
            let workshopID = isWorkshop && !name.isEmpty && name.allSatisfy(\.isNumber) ? name : nil
            let date: Date
            if let existing = additionIndex.paths[path] {
                date = existing
            } else if let workshopID, let existing = additionIndex.workshopIDs[workshopID] {
                date = existing
                additionIndex.paths[path] = existing
                changed = true
            } else {
                date = inferredAdditionDate(at: wallpaper.wallpaperDirectory)
                additionIndex.paths[path] = date
                if let workshopID {
                    additionIndex.workshopIDs[workshopID] = date
                }
                changed = true
            }
            result[wallpaper.id] = date
        }
        if changed {
            persistAdditionIndexLocked()
        }
        additionIndexLock.unlock()
        return result
    }

    func recordAdded(at url: URL, workshopID: String? = nil, date: Date = Date()) {
        let path = url.standardizedFileURL.path
        additionIndexLock.lock()
        let pathChanged = additionIndex.paths[path] != date
        let workshopChanged = workshopID.map { additionIndex.workshopIDs[$0] != date } ?? false
        if pathChanged || workshopChanged {
            additionIndex.paths[path] = date
            if let workshopID {
                additionIndex.workshopIDs[workshopID] = date
            }
            persistAdditionIndexLocked()
        }
        additionIndexLock.unlock()
    }

    private func workshopID(for wallpaper: WEWallpaper) -> String? {
        guard isWorkshopSource(wallpaper) else { return nil }
        let value = wallpaper.wallpaperDirectory.lastPathComponent
        guard !value.isEmpty, value.allSatisfy(\.isNumber) else { return nil }
        return value
    }

    private func inferredAdditionDate(at directory: URL) -> Date {
        let directoryValues = try? directory.resourceValues(forKeys: [.creationDateKey, .contentModificationDateKey])
        let projectValues = try? directory.appending(path: "project.json")
            .resourceValues(forKeys: [.creationDateKey, .contentModificationDateKey])
        return directoryValues?.creationDate
            ?? projectValues?.creationDate
            ?? directoryValues?.contentModificationDate
            ?? projectValues?.contentModificationDate
            ?? .distantPast
    }

    private func persistAdditionIndexLocked() {
        do {
            try fm.createDirectory(at: additionIndexURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            try encoder.encode(additionIndex).write(to: additionIndexURL, options: .atomic)
        } catch {
            NSLog("[Mirage] Failed to persist library addition index: %@", error.localizedDescription)
        }
    }

    /// Records what a preset's cached resolution rests on. Non-presets get nil
    /// and cost nothing.
    private func makeDependencyProbe(for wallpaper: WEWallpaper) -> DependencyProbe? {
        guard let dependencyID = wallpaper.presetDependency?.rawValue else { return nil }
        guard wallpaper.presetStatus == .resolved else {
            return DependencyProbe(dependencyID: dependencyID,
                                   resolvedDirectory: nil,
                                   resolvedSignature: nil,
                                   resolvedEntryPath: nil)
        }
        // A resolved preset renders out of the base wallpaper's directory.
        let baseDirectory = wallpaper.renderDirectory
        return DependencyProbe(dependencyID: dependencyID,
                               resolvedDirectory: baseDirectory,
                               resolvedSignature: projectSignature(at: baseDirectory),
                               resolvedEntryPath: wallpaper.resolvedEntryURL.path)
    }

    /// True when a cached preset can be reused. Costs one or two `stat()`s per
    /// preset per refresh; non-presets short-circuit immediately.
    private func isDependencyProbeStillValid(_ probe: DependencyProbe?) -> Bool {
        guard let probe else { return true }
        guard let directory = probe.resolvedDirectory else {
            // Was unresolved. Any candidate directory appearing means the base
            // may now be installed, so re-resolve.
            return workshopItemDirectories(for: probe.dependencyID).isEmpty
        }
        // Was resolved. The base's manifest must still be there and unchanged,
        // and its entry file must still exist — `WEWallpaper.load` required
        // both, and deleting either invalidates this preset.
        //
        // For a chained preset the recorded directory is the *ultimate* base, so
        // the immediate dependency is checked separately: removing that middle
        // link leaves the ultimate base intact and would otherwise go unnoticed.
        guard !workshopItemDirectories(for: probe.dependencyID).isEmpty else { return false }
        guard projectSignature(at: directory) == probe.resolvedSignature else { return false }
        guard let entryPath = probe.resolvedEntryPath else { return false }
        return fm.fileExists(atPath: entryPath)
    }

    /// mtime#size of a wallpaper directory's project.json, or nil if absent.
    private func projectSignature(at directory: URL) -> String? {
        let projectURL = directory.appending(path: "project.json")
        guard let values = try? projectURL.resourceValues(
            forKeys: [.contentModificationDateKey, .fileSizeKey]) else { return nil }
        return "\(values.contentModificationDate?.timeIntervalSince1970 ?? 0)#\(values.fileSize ?? 0)"
    }

    // MARK: - 导入

    @discardableResult
    func importWallpaperFolder(at url: URL) throws -> URL {
        guard (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true else {
            throw WPImportError.doesNotContainWallpaper
        }
        guard fm.fileExists(atPath: url.appending(path: "project.json").path) else {
            throw WPImportError.doesNotContainWallpaper
        }
        let dest = uniqueDestination(for: url.lastPathComponent)
        do {
            try fm.copyItem(at: url, to: dest)
        } catch {
            throw WPImportError.copyFailed(error.localizedDescription)
        }
        recordAdded(at: dest)
        libraryDidChange(at: dest)
        return dest
    }

    @discardableResult
    func importVideoFile(at url: URL) throws -> URL {
        let ext = url.pathExtension.lowercased()
        guard ["mp4", "mov", "m4v"].contains(ext) else {
            throw WPImportError.unsupportedType
        }
        let baseName = url.deletingPathExtension().lastPathComponent
        let dest = uniqueDestination(for: baseName)
        do {
            try fm.createDirectory(at: dest, withIntermediateDirectories: true)
            let fileName = url.lastPathComponent
            try fm.copyItem(at: url, to: dest.appending(path: fileName))

            let previewName = "preview.jpg"
            if let jpeg = try? Self.generateThumbnail(for: url) {
                try? jpeg.write(to: dest.appending(path: previewName), options: .atomic)
            }

            let project = WEProject(file: fileName,
                                    preview: previewName,
                                    title: baseName,
                                    type: "video")
            let data = try JSONEncoder().encode(project)
            try data.write(to: dest.appending(path: "project.json"), options: .atomic)
        } catch let e as WPImportError {
            throw e
        } catch {
            throw WPImportError.copyFailed(error.localizedDescription)
        }
        recordAdded(at: dest)
        libraryDidChange(at: dest)
        return dest
    }

    static let pictureTypes: [UTType] = [.png, .jpeg, .heic, .heif, .gif, .tiff, .bmp, .webP]

    static func isAnimatedPicture(_ source: CGImageSource, type: UTType) -> Bool {
        CGImageSourceGetCount(source) > 1 && (type == .gif || type == .png || type == .webP)
    }

    @discardableResult
    func importPicture(at url: URL, batch: PictureImportBatch) throws -> URL? {
        let directory = canonicalImportDirectory()
        let stage = directory.appending(path: ".mirage-picture-\(UUID().uuidString)", directoryHint: .isDirectory)
        let title = url.deletingPathExtension().lastPathComponent
        let name = title.trimmingCharacters(in: CharacterSet(charactersIn: ". "))
        let original = "original." + url.pathExtension.lowercased()
        let copy = stage.appending(path: original)
        let destination: URL
        let replacement: PictureImportBatch.Entry?
        do {
            try fm.createDirectory(at: stage, withIntermediateDirectories: false)
            defer { try? fm.removeItem(at: stage) }
            let resolved = url.resolvingSymlinksInPath()
            guard try resolved.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else {
                throw WPImportError.invalidImage
            }
            try fm.copyItem(at: resolved, to: copy)
            guard let source = CGImageSourceCreateWithURL(copy as CFURL, nil),
                  let identifier = CGImageSourceGetType(source) as String?,
                  let actual = UTType(identifier),
                  Self.pictureTypes.contains(where: { actual.conforms(to: $0) }),
                  let size = WallpaperPicture.dimensions(source),
                  let preview = WallpaperPicture.decode(source, maxPixel: 640) else {
                throw WPImportError.invalidImage
            }
            let animated = Self.isAnimatedPicture(source, type: actual)
            let base = name.isEmpty ? "Image" : name
            switch try batch.destination(for: url, copy: copy, preview: preview, animated: animated,
                                         directory: directory, name: base) {
            case .skip: return nil
            case .create:
                destination = uniqueDestination(for: base, in: directory)
                replacement = nil
            case .replace(let entry):
                destination = entry.directory
                replacement = entry
            }
            let previewName = "preview-\(UUID().uuidString).jpg"
            guard let output = CGImageDestinationCreateWithURL(stage.appending(path: previewName) as CFURL,
                                                                UTType.jpeg.identifier as CFString, 1, nil) else {
                throw WPImportError.invalidImage
            }
            CGImageDestinationAddImage(output, preview, [kCGImageDestinationLossyCompressionQuality: 0.9] as CFDictionary)
            guard CGImageDestinationFinalize(output) else { throw WPImportError.invalidImage }
            if animated {
                try PictureMovie.write(source: copy, to: stage.appending(path: "animation.mp4"),
                                       size: PictureMovie.frameSize(size), animated: true, fill: "stretch")
            }
            let projectURL = stage.appending(path: "project.json")
            let file = animated ? "animation.mp4" : original
            guard directory == canonicalImportDirectory() else {
                throw WPImportError.batch(L("壁纸已更改或不可用，请刷新后重试。"))
            }
            if let replacement {
                var manifest = replacement.manifest
                manifest["file"] = file
                manifest["preview"] = previewName
                try JSONSerialization.data(withJSONObject: manifest).write(to: projectURL, options: .atomic)
                try replacement.validate()
                _ = try fm.replaceItemAt(destination, withItemAt: stage)
            } else {
                let project = WEProject(file: file, preview: previewName, title: title, type: animated ? "video" : "image")
                try JSONEncoder().encode(project).write(to: projectURL, options: .atomic)
                try fm.moveItem(at: stage, to: destination)
            }
        } catch let error as WPImportError {
            throw error
        } catch let error as WallpaperBakeError {
            throw WPImportError.batch(error.localizedDescription)
        } catch {
            throw WPImportError.copyFailed(error.localizedDescription)
        }
        batch.committed(destination, replacing: replacement != nil)
        if replacement == nil { recordAdded(at: destination) }
        libraryDidChange(at: destination)
        return destination
    }

    @discardableResult
    func importAny(at url: URL, batch: PictureImportBatch) throws -> URL? {
        let isDir = (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
        if isDir {
            return try importWallpaperFolder(at: url)
        } else if let type = UTType(filenameExtension: url.pathExtension),
                  Self.pictureTypes.contains(where: { type.conforms(to: $0) }) || url.pathExtension.lowercased() == "apng" {
            return try importPicture(at: url, batch: batch)
        } else {
            return try importVideoFile(at: url)
        }
    }

    private func canonicalImportDirectory() -> URL {
        let root = importedDirectory
        guard let path = try? root.resourceValues(forKeys: [.canonicalPathKey]).canonicalPath else { return root }
        return URL(fileURLWithPath: path, isDirectory: true)
    }

    private func uniqueDestination(for name: String, in root: URL? = nil) -> URL {
        let base = root ?? importedDirectory
        var dest = base.appending(path: name, directoryHint: .isDirectory)
        var counter = 1
        while fm.fileExists(atPath: dest.path) {
            dest = base.appending(path: "\(name)_\(counter)", directoryHint: .isDirectory)
            counter += 1
        }
        return dest
    }

    static func generateThumbnail(for videoURL: URL) throws -> Data? {
        let asset = AVURLAsset(url: videoURL)
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        let time = CMTimeMake(value: 1, timescale: 1)
        let cgImage = try generator.copyCGImage(at: time, actualTime: nil)
        let rep = NSBitmapImageRep(cgImage: cgImage)
        return rep.representation(using: .jpeg, properties: [.compressionFactor: 0.85])
    }

    struct RemovalTarget {
        let directory: URL
        let title: String
        let identity: String?

        init(_ wallpaper: WEWallpaper) {
            directory = wallpaper.wallpaperDirectory
            title = wallpaper.project.title
            identity = WallpaperLibrary.projectIdentity(at: directory)
        }
    }

    static func projectIdentity(at directory: URL) -> String? {
        var folder = stat(), project = stat()
        guard lstat(directory.path, &folder) == 0, folder.st_mode & S_IFMT == S_IFDIR,
              lstat(directory.appending(path: "project.json").path, &project) == 0,
              project.st_mode & S_IFMT == S_IFREG else { return nil }
        return "\(folder.st_dev):\(folder.st_ino):\(project.st_ino):\(project.st_mtimespec.tv_sec):\(project.st_mtimespec.tv_nsec)"
    }

    func remove(_ targets: [RemovalTarget], permanently: Bool) -> (removed: [URL], failures: [String]) {
        let roots = Set(sourceDirectories.map { $0.standardizedFileURL.resolvingSymlinksInPath().path })
        var removed = [URL]()
        var failures = [String]()
        for target in targets {
            let url = target.directory
            do {
                guard roots.contains(url.deletingLastPathComponent().standardizedFileURL.resolvingSymlinksInPath().path),
                      let identity = target.identity, identity == Self.projectIdentity(at: url) else {
                    throw WPImportError.batch(L("壁纸已更改或不可用，请刷新后重试。"))
                }
                if permanently {
                    try fm.removeItem(at: url)
                } else {
                    try fm.trashItem(at: url, resultingItemURL: nil)
                }
                removed.append(url)
            } catch {
                failures.append("\(target.title) — \(error.localizedDescription)")
            }
        }
        if !removed.isEmpty { libraryDidChange() }
        return (removed, failures)
    }

    @discardableResult
    func removeManagedWorkshopItem(workshopId: String) throws -> URL? {
        guard !workshopId.isEmpty, workshopId.allSatisfy(\.isNumber) else { return nil }
        let directory = managedWorkshopDirectory.appending(path: workshopId, directoryHint: .isDirectory)
        guard fm.fileExists(atPath: directory.path) else { return nil }
        try fm.removeItem(at: directory)
        libraryDidChange(at: directory)
        return directory
    }

    func isImported(_ wallpaper: WEWallpaper) -> Bool {
        wallpaper.wallpaperDirectory.path.hasPrefix(importedDirectory.path)
    }

    /// True when a wallpaper lives in one of the Steam sources. This
    /// is intentionally separate from `isImported`: a numeric folder name in a
    /// user-selected import directory is not enough evidence that it is a
    /// Workshop item.
    func isWorkshopSource(_ wallpaper: WEWallpaper, in sources: [WallpaperLibrarySource]? = nil) -> Bool {
        let path = wallpaper.wallpaperDirectory.standardizedFileURL.path
        return (sources ?? librarySources).contains { source in
            guard source.role != .imported else { return false }
            let prefix = source.url.standardizedFileURL.path
            return path == prefix || path.hasPrefix(prefix + "/")
        }
    }

    // MARK: - Directory Monitoring

    func startMonitoringWorkshopDirectory(onChange: @escaping () -> Void) {
        cancelDirectoryMonitors()
        monitoringCallback = onChange

        for directory in sourceDirectories {
            let descriptor = open(directory.path, O_EVTONLY)
            guard descriptor >= 0 else { continue }
            let source = DispatchSource.makeFileSystemObjectSource(
                fileDescriptor: descriptor,
                eventMask: [.write, .delete, .rename],
                queue: .main
            )
            source.setEventHandler { [weak self] in
                guard let self else { return }
                self.pendingDirectoryChange?.cancel()
                let pending = DispatchWorkItem { [weak self] in
                    self?.pendingDirectoryChange = nil
                    onChange()
                    self?.libraryDidChange(at: nil)
                }
                self.pendingDirectoryChange = pending
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.2, execute: pending)
            }
            source.setCancelHandler { close(descriptor) }
            directoryMonitors.append(DirectoryMonitor(source: source, descriptor: descriptor))
            source.resume()
        }
    }

    func stopMonitoringWorkshopDirectory() {
        monitoringCallback = nil
        cancelDirectoryMonitors()
    }

    private func cancelDirectoryMonitors() {
        pendingDirectoryChange?.cancel()
        pendingDirectoryChange = nil
        directoryMonitors.forEach { $0.source.cancel() }
        directoryMonitors.removeAll()
    }

    private func restartMonitoringIfNeeded() {
        guard let callback = monitoringCallback else { return }
        startMonitoringWorkshopDirectory(onChange: callback)
    }

    func libraryDidChange(at url: URL? = nil) {
        loadCacheLock.lock()
        if let url {
            loadCache.removeValue(forKey: url.standardizedFileURL.path)
        } else {
            loadCache.removeAll()
        }
        loadCacheLock.unlock()
        WEWallpaper.invalidateSizeCache()
        NotificationCenter.default.post(name: .wallpaperLibraryChanged, object: url)
    }
}

extension Notification.Name {
    static let wallpaperLibraryChanged = Notification.Name("wallpaperLibraryChanged")
}
