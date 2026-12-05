//
//  Mirage Wallpaper
//
//  Copyright © 2026 王孝慈. All rights reserved.
//

import CryptoKit
import Darwin
import Foundation

enum MirageSyncManifestBuilder {
    struct Metadata: Sendable {
        let transferID: String
        let wallpaperID: String
        let sourceKind: MirageSyncProtocol.SourceKind
        let contentRating: String
        let description: String
        let baked: Bool
        let dependencyID: String
        let titleOverride: String?

        static func local(wallpaperID: String = "") -> Metadata {
            Metadata(
                transferID: UUID().uuidString,
                wallpaperID: wallpaperID,
                sourceKind: .local,
                contentRating: "Unknown",
                description: "",
                baked: false,
                dependencyID: "",
                titleOverride: nil
            )
        }
    }

    static func build(
        directory: URL,
        metadata: Metadata? = nil,
        isCancelled: () -> Bool = { false },
        onProgress: ((UInt64, UInt64, String) -> Void)? = nil
    ) throws -> MirageSyncTransferOffer {
        guard isPlainDirectory(directory.path) else {
            throw MirageSyncError.invalidManifest("Invalid wallpaper directory or symlink")
        }
        let projectURL = directory.appending(path: "project.json", directoryHint: .notDirectory)
        guard isRegularFileWithoutSymlink(projectURL.path) else {
            throw MirageSyncError.invalidManifest("Missing or invalid project.json")
        }
        let projectData = try Data(contentsOf: projectURL)
        guard !projectData.isEmpty, UInt64(projectData.count) <= MirageSyncProtocol.maxProjectJSONBytes else {
            throw MirageSyncError.invalidManifest("project.json size out of bounds")
        }
        let project = try parseProjectJSON(projectData)
        if let dep = project["dependency"], !(dep is NSNull),
           project["preset"] is [String: Any] {
            throw MirageSyncError.invalidManifest("Unmaterialized preset wallpaper cannot be transferred directly")
        }
        let type = (MirageSyncProtocol.nonNullString(project["type"]) ?? "").lowercased()
        guard MirageSyncProtocol.isSupportedWallpaperType(type) else {
            throw MirageSyncError.invalidManifest("Unsupported wallpaper type: \(type)")
        }
        try verifyEntryExists(directory: directory, project: project, type: type)

        let effective = metadata ?? .local()
        let transferID = effective.transferID.isEmpty ? UUID().uuidString : effective.transferID
        let rawTitle = effective.titleOverride
            ?? MirageSyncProtocol.nonNullString(project["title"])
            ?? "Untitled Wallpaper"
        let trimmedTitle = rawTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        let title = trimmedTitle.isEmpty ? "Untitled Wallpaper" : trimmedTitle
        let rating = effective.contentRating != "Unknown"
            ? effective.contentRating
            : (MirageSyncProtocol.nonNullString(project["contentrating"]) ?? "Unknown")
        let description = !effective.description.isEmpty
            ? effective.description
            : (MirageSyncProtocol.nonNullString(project["description"]) ?? "")
        let baked = effective.baked || (MirageSyncProtocol.strictBool(project["mirage_baked"]) ?? false)
        let projectDep = MirageSyncProtocol.nonNullString(project["dependency"]) ?? ""
        let dependencyID = !effective.dependencyID.isEmpty
            ? effective.dependencyID
            : projectDep.trimmingCharacters(in: .whitespacesAndNewlines)

        var collected = try collectFiles(in: directory, isCancelled: isCancelled)
        collected.sort { $0.relativePath.utf8.lexicographicallyPrecedes($1.relativePath.utf8) }

        var totalBytes: UInt64 = 0
        for item in collected {
            guard MirageSyncProtocol.maxTotalBytes - totalBytes >= item.size else {
                throw MirageSyncError.invalidManifest("Wallpaper exceeds 32 GiB limit")
            }
            totalBytes += item.size
        }

        var entries: [MirageSyncFileEntry] = []
        entries.reserveCapacity(collected.count)
        var hashed: UInt64 = 0
        for (index, item) in collected.enumerated() {
            if isCancelled() || Task.isCancelled {
                throw MirageSyncError.cancelled
            }
            let digest = try sha256File(at: item.url, isCancelled: isCancelled)
            hashed += item.size
            onProgress?(hashed, totalBytes, item.relativePath)
            entries.append(MirageSyncFileEntry(
                index: index,
                path: item.relativePath,
                size: item.size,
                sha256: digest
            ))
        }

        let offer = MirageSyncTransferOffer(
            transferID: transferID,
            wallpaperID: effective.wallpaperID,
            sourceKind: effective.sourceKind.rawValue,
            title: title,
            type: type,
            contentRating: rating,
            description: description,
            baked: baked,
            dependencyID: dependencyID,
            totalBytes: totalBytes,
            files: entries
        )
        try MirageSyncProtocol.validateOffer(offer)
        return offer
    }

    static func parseProjectJSON(_ data: Data) throws -> [String: Any] {
        let slice = data.starts(with: [0xEF, 0xBB, 0xBF]) ? Data(data.dropFirst(3)) : data
        guard String(data: slice, encoding: .utf8) != nil else {
            throw MirageSyncError.invalidManifest("project.json is not valid UTF-8")
        }
        if let direct = try? JSONSerialization.jsonObject(with: data, options: []) as? [String: Any] {
            return direct
        }
        throw MirageSyncError.invalidManifest("project.json is not a valid JSON object")
    }

    static func resolveContainedNoLinks(root: URL, relativePath: String) throws -> URL {
        guard MirageSyncProtocol.isSafeRelativePath(relativePath),
              isPlainDirectory(root.path),
              PathContainment.isContained(relativePath, in: root) else {
            throw MirageSyncError.invalidManifest("Unsafe path: \(relativePath)")
        }
        var current = root
        let segments = relativePath.split(separator: "/")
        for (idx, segment) in segments.enumerated() {
            let isLast = idx == segments.count - 1
            current = current.appending(
                path: String(segment),
                directoryHint: isLast ? .notDirectory : .isDirectory
            )
            if isSymbolicLink(current.path) {
                throw MirageSyncError.invalidManifest("Symbolic link not allowed: \(relativePath)")
            }
        }
        return current
    }

    static func sha256File(at url: URL, isCancelled: () -> Bool = { false }) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256()
        while true {
            if isCancelled() || Task.isCancelled {
                throw MirageSyncError.cancelled
            }
            let chunk = try handle.read(upToCount: MirageSyncProtocol.defaultChunkSize) ?? Data()
            if chunk.isEmpty { break }
            hasher.update(data: chunk)
        }
        return MirageSyncCrypto.hexEncode(Data(hasher.finalize()))
    }

    static func isSymbolicLink(_ path: String) -> Bool {
        var st = stat()
        guard lstat(path, &st) == 0 else { return false }
        return (st.st_mode & S_IFMT) == S_IFLNK
    }

    static func isPlainDirectory(_ path: String) -> Bool {
        var st = stat()
        guard lstat(path, &st) == 0 else { return false }
        return (st.st_mode & S_IFMT) == S_IFDIR
    }

    static func isRegularFileWithoutSymlink(_ path: String) -> Bool {
        var st = stat()
        guard lstat(path, &st) == 0 else { return false }
        return (st.st_mode & S_IFMT) == S_IFREG
    }

    static func fileSize(at url: URL) -> UInt64? {
        var st = stat()
        guard lstat(url.path, &st) == 0 else { return nil }
        return UInt64(max(0, st.st_size))
    }

    // MARK: - Private Helpers

    private struct CollectedFile {
        let relativePath: String
        let url: URL
        let size: UInt64
    }

    private static func verifyEntryExists(
        directory: URL,
        project: [String: Any],
        type: String
    ) throws {
        guard let rawFile = MirageSyncProtocol.nonNullString(project["file"]),
              !rawFile.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw MirageSyncError.invalidManifest("project.json missing required file entry")
        }
        guard !rawFile.contains("\0"),
              !rawFile.contains("\\"),
              !rawFile.hasPrefix("/"),
              !rawFile.hasSuffix("/"),
              !rawFile.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7F }),
              PathContainment.isContained(rawFile, in: directory) else {
            throw MirageSyncError.invalidManifest("Unsafe project.json file entry: \(rawFile)")
        }

        if let rawPreview = project["preview"], !(rawPreview is NSNull) {
            guard let preview = rawPreview as? String else {
                throw MirageSyncError.invalidManifest("Invalid preview field in project.json")
            }
            if !preview.isEmpty {
                guard !preview.contains("\0"),
                      !preview.contains("\\"),
                      !preview.hasPrefix("/"),
                      !preview.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7F }),
                      PathContainment.isContained(preview, in: directory) else {
                    throw MirageSyncError.invalidManifest("Unsafe project.json preview entry: \(preview)")
                }
                var normalizedPreview = preview
                while normalizedPreview.hasPrefix("./") {
                    normalizedPreview.removeFirst(2)
                }
                if !normalizedPreview.isEmpty {
                    _ = try resolveContainedNoLinks(root: directory, relativePath: normalizedPreview)
                }
            }
        }

        var relative = rawFile
        while relative.hasPrefix("./") {
            relative.removeFirst(2)
        }
        if type == "scene" {
            let pkgRelative = ((relative as NSString).deletingPathExtension) + ".pkg"
            let pkgCandidate = try resolveContainedNoLinks(root: directory, relativePath: pkgRelative)
            if isRegularFileWithoutSymlink(pkgCandidate.path) { return }
            if pkgRelative != "scene.pkg" {
                let fallbackPkg = try resolveContainedNoLinks(root: directory, relativePath: "scene.pkg")
                if isRegularFileWithoutSymlink(fallbackPkg.path) { return }
            }
        }
        let candidate = try resolveContainedNoLinks(root: directory, relativePath: relative)
        if isRegularFileWithoutSymlink(candidate.path) { return }
        throw MirageSyncError.invalidManifest("Wallpaper entry file missing: \(rawFile)")
    }

    private static func collectFiles(
        in directory: URL,
        isCancelled: () -> Bool
    ) throws -> [CollectedFile] {
        let rootResolved = directory.standardizedFileURL.resolvingSymlinksInPath()
        let rootPrefix = rootResolved.path.hasSuffix("/") ? rootResolved.path : rootResolved.path + "/"
        guard let enumerator = FileManager.default.enumerator(
            at: rootResolved,
            includingPropertiesForKeys: [.isSymbolicLinkKey, .isRegularFileKey, .isDirectoryKey, .fileSizeKey],
            options: []
        ) else {
            throw MirageSyncError.invalidManifest("Unable to enumerate wallpaper directory")
        }

        var list: [CollectedFile] = []
        var lowerPaths = Set<String>()
        for case let url as URL in enumerator {
            if isCancelled() || Task.isCancelled {
                throw MirageSyncError.cancelled
            }
            if isSymbolicLink(url.path) {
                throw MirageSyncError.invalidManifest("Symbolic link not allowed: \(url.lastPathComponent)")
            }
            let values = try url.resourceValues(forKeys: [
                .isSymbolicLinkKey,
                .isRegularFileKey,
                .isDirectoryKey,
                .fileSizeKey,
            ])
            if values.isSymbolicLink == true {
                throw MirageSyncError.invalidManifest("Symbolic link not allowed: \(url.lastPathComponent)")
            }
            if values.isDirectory == true { continue }
            guard values.isRegularFile == true else {
                throw MirageSyncError.invalidManifest("Unsupported special file: \(url.lastPathComponent)")
            }
            let itemPath = url.standardizedFileURL.path
            guard itemPath.hasPrefix(rootPrefix) else {
                throw MirageSyncError.invalidManifest("Enumerated file escapes root")
            }
            let relative = String(itemPath.dropFirst(rootPrefix.count))
            guard MirageSyncProtocol.isSafeRelativePath(relative) else {
                throw MirageSyncError.invalidManifest("Unsafe relative path: \(relative)")
            }
            guard lowerPaths.insert(relative.lowercased()).inserted else {
                throw MirageSyncError.invalidManifest("Case-insensitive duplicate path: \(relative)")
            }
            guard list.count < MirageSyncProtocol.maxFiles else {
                throw MirageSyncError.invalidManifest("Too many files (max \(MirageSyncProtocol.maxFiles))")
            }
            let size = UInt64(max(0, values.fileSize ?? 0))
            list.append(CollectedFile(relativePath: relative, url: url, size: size))
        }
        guard !list.isEmpty else {
            throw MirageSyncError.invalidManifest("Wallpaper directory contains no files")
        }
        return list
    }
}
