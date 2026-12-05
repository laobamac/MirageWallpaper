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
        let entryURL = URL(fileURLWithPath: entry).standardizedFileURL.resolvingSymlinksInPath()
        guard entryURL.path.hasPrefix(source.path + "/"),
              FileManager.default.isReadableFile(atPath: entryURL.path),
              FileManager.default.isReadableFile(atPath: source.appendingPathComponent("project.json").path) else {
            throw MirageScreenSaverError.invalidConfiguration
        }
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
                try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
                for item in items {
                    let target = staging.appendingPathComponent(item.relative, isDirectory: item.directory)
                    if item.directory {
                        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
                    } else {
                        try FileManager.default.copyItem(at: item.source, to: target)
                    }
                }
                guard try inventory(root) == items else { throw MirageScreenSaverError.invalidConfiguration }
                try FileManager.default.moveItem(at: staging, to: destination)
            }
            mappings[path] = destination.path
            mappings[root.path] = destination.path
        }
        func remap(_ path: String) -> String {
            for source in mappings.keys.sorted(by: { $0.count > $1.count }) {
                if path == source { return mappings[source]! }
                if path.hasPrefix(source + "/") { return mappings[source]! + path.dropFirst(source.count) }
            }
            return path
        }
        var result = configuration
        result["renderDirectory"] = remap(directory)
        result["entryPath"] = remap(entry)
        result["assetOverlayDirectories"] = overlays.map(remap)
        result["webResourceMappings"] = mappings
        return result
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
