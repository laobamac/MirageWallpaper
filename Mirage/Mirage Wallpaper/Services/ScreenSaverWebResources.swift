//
//  ScreenSaverWebResources.swift
//  Mirage Wallpaper
//
//  Created by 王孝慈 on 2026/12/5.
//  Copyright © 2026 王孝慈. All rights reserved.
//

import CryptoKit
import Foundation

enum ScreenSaverWebResources {
    struct Deployment: Sendable {
        let renderDirectory: URL
        let entryURL: URL
        let overlays: [URL]
        let mappings: [String: String]
    }

    private struct Item: Equatable {
        let relative: String
        let source: URL
        let directory: Bool
        let size: Int
        let modified: Date
    }

    static func prepare(_ configuration: [String: Any], cache: URL) throws -> [String: Any] {
        guard let directory = configuration["renderDirectory"] as? String,
              let entry = configuration["entryPath"] as? String else {
            throw MirageScreenSaverError.invalidConfiguration
        }
        let overlays = configuration["assetOverlayDirectories"] as? [String] ?? []
        let source = URL(fileURLWithPath: directory).standardizedFileURL.resolvingSymlinksInPath()
        try validate(root: source, entry: URL(fileURLWithPath: entry))
        var mappings = configuration["webResourceMappings"] as? [String: String] ?? [:]
        let home = FileManager.default.homeDirectoryForCurrentUser
        let protected = ["Desktop", "Documents", "Downloads", "Library/CloudStorage"].map {
            home.appendingPathComponent($0).standardizedFileURL.resolvingSymlinksInPath().path
        }
        for path in [directory] + overlays {
            let root = URL(fileURLWithPath: path).standardizedFileURL.resolvingSymlinksInPath()
            guard protected.contains(where: { root.path == $0 || root.path.hasPrefix($0 + "/") }) else {
                if path != root.path { mappings[path] = root.path }
                continue
            }
            let items = try inventory(root)
            var hash = SHA256()
            hash.update(data: Data(root.path.utf8))
            for item in items {
                hash.update(data: Data("\u{0}\(item.relative)\u{0}\(item.source.path)\u{0}\(item.directory)\u{0}\(item.size)\u{0}\(item.modified.timeIntervalSince1970)".utf8))
            }
            let name = hash.finalize().map { String(format: "%02x", $0) }.joined()
            let destination = cache.appendingPathComponent(name, isDirectory: true)
            if !FileManager.default.fileExists(atPath: destination.path) {
                try FileManager.default.createDirectory(at: cache, withIntermediateDirectories: true)
                let staging = cache.appendingPathComponent(".\(UUID().uuidString)", isDirectory: true)
                defer { try? FileManager.default.removeItem(at: staging) }
                try copy(root: root, items: items, to: staging)
                try FileManager.default.moveItem(at: staging, to: destination)
            }
            mappings[path] = destination.path
            mappings[root.path] = destination.path
        }
        var result = configuration
        result["renderDirectory"] = MirageWebResourcePaths.remap(directory, using: mappings)
        result["entryPath"] = MirageWebResourcePaths.remap(entry, using: mappings)
        result["assetOverlayDirectories"] = overlays.map { MirageWebResourcePaths.remap($0, using: mappings) }
        if let preview = configuration["webPreviewPath"] as? String {
            result["webPreviewPath"] = MirageWebResourcePaths.remap(preview, using: mappings)
        }
        result["webResourceMappings"] = mappings
        return result
    }

    static func deploy(_ wallpaper: WEWallpaper, to destination: URL) throws -> Deployment {
        let base = wallpaper.renderDirectory
        guard let entry = PathContainment.containedURLPreservingShape(wallpaper.project.file, in: base),
              entry.path.hasPrefix(base.standardizedFileURL.path + "/") else {
            throw MirageScreenSaverError.invalidConfiguration
        }
        let root = base.standardizedFileURL.resolvingSymlinksInPath()
        try validate(root: root, entry: entry)
        let renderDirectory = destination.appendingPathComponent("render", isDirectory: true)
        try copy(root: root, items: inventory(root), to: renderDirectory)
        var destinations = [root: renderDirectory]
        var mappings = [base.path: renderDirectory.path]
        mappings[base.standardizedFileURL.path] = renderDirectory.path
        mappings[root.path] = renderDirectory.path
        let overlays = try wallpaper.assetOverlayDirectories.enumerated().map { index, overlay in
            let source = overlay.standardizedFileURL.resolvingSymlinksInPath()
            let directory: URL
            if let existing = destinations[source] {
                directory = existing
            } else {
                directory = destination.appendingPathComponent("overlays/\(index)", isDirectory: true)
                try copy(root: source, items: inventory(source), to: directory)
                destinations[source] = directory
            }
            mappings[overlay.path] = directory.path
            mappings[overlay.standardizedFileURL.path] = directory.path
            mappings[source.path] = directory.path
            return directory
        }
        let relative = String(entry.path.dropFirst(base.standardizedFileURL.path.count + 1))
        return Deployment(renderDirectory: renderDirectory, entryURL: renderDirectory.appendingPathComponent(relative),
                          overlays: overlays, mappings: mappings)
    }

    private static func validate(root: URL, entry: URL) throws {
        let resolved = entry.standardizedFileURL.resolvingSymlinksInPath()
        let manifest = root.appendingPathComponent("project.json").resolvingSymlinksInPath()
        guard resolved.path.hasPrefix(root.path + "/"), manifest.path.hasPrefix(root.path + "/"),
              (try? resolved.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true,
              FileManager.default.isReadableFile(atPath: resolved.path),
              FileManager.default.isReadableFile(atPath: manifest.path) else {
            throw MirageScreenSaverError.invalidConfiguration
        }
    }

    private static func copy(root: URL, items: [Item], to destination: URL) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: destination, withIntermediateDirectories: true)
        for item in items {
            let target = destination.appendingPathComponent(item.relative, isDirectory: item.directory)
            if item.directory {
                try fm.createDirectory(at: target, withIntermediateDirectories: true)
            } else {
                try fm.copyItem(at: item.source, to: target)
            }
        }
        guard try inventory(root) == items else { throw MirageScreenSaverError.invalidConfiguration }
    }

    private static func inventory(_ root: URL) throws -> [Item] {
        var items: [Item] = []
        var ancestors: Set<URL> = []
        func visit(_ directory: URL, relative: String, depth: Int) throws {
            let resolved = directory.resolvingSymlinksInPath().standardizedFileURL
            guard depth < 64, !ancestors.contains(resolved),
                  resolved == root || resolved.path.hasPrefix(root.path + "/") else {
                throw MirageScreenSaverError.invalidConfiguration
            }
            ancestors.insert(resolved)
            defer { ancestors.remove(resolved) }
            let children = try FileManager.default.contentsOfDirectory(at: resolved,
                includingPropertiesForKeys: [.isDirectoryKey, .isRegularFileKey, .fileSizeKey, .contentModificationDateKey])
            for child in children.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
                if child.lastPathComponent == ".git" { continue }
                let source = child.resolvingSymlinksInPath().standardizedFileURL
                guard source.path.hasPrefix(root.path + "/") else {
                    throw MirageScreenSaverError.invalidConfiguration
                }
                let values = try source.resourceValues(forKeys: [.isDirectoryKey, .isRegularFileKey, .fileSizeKey, .contentModificationDateKey])
                let path = relative.isEmpty ? child.lastPathComponent : relative + "/" + child.lastPathComponent
                let directory = values.isDirectory == true
                guard directory || values.isRegularFile == true else { throw MirageScreenSaverError.invalidConfiguration }
                items.append(Item(relative: path, source: source, directory: directory,
                                  size: values.fileSize ?? 0, modified: values.contentModificationDate ?? .distantPast))
                if directory { try visit(source, relative: path, depth: depth + 1) }
            }
        }
        try visit(root, relative: "", depth: 0)
        return items
    }
}
