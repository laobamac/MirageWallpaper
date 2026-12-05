//
//  Mirage Wallpaper
//
//  Copyright © 2026 王孝慈. All rights reserved.
//

import Foundation

struct MirageSyncIngestResult: Equatable, Sendable {
    let savedID: String
    let destinationDirectory: URL
    let type: String
    let title: String
    let replaced: Bool
    let skipped: Bool
    let isWorkshop: Bool
}

struct MirageSyncIngestRequest: Sendable {
    let workshopID: String
    let sourceKind: MirageSyncProtocol.SourceKind
    let titleFallback: String
    let conflictPolicy: MirageSyncProtocol.ConflictPolicy
}

/// Validates staged incoming wallpaper directories (`video`, `scene`, `web`) and atomically
/// moves them into `MirageWallpaper`'s managed workshop or local imported wallpaper library.
enum MirageSyncLibraryIngestor {
    static let staleStageMaxAge: TimeInterval = 24 * 60 * 60
    private static let ingestLock = NSLock()

    static func ingestDirectory(
        managedWorkshopDir: URL,
        importedDir: URL,
        stagedDir: URL,
        request: MirageSyncIngestRequest,
        isAuthorized: () -> Bool = { true },
        isCancelled: () -> Bool = { false },
        verifyLoadable: ((URL) throws -> Void)? = nil
    ) throws -> MirageSyncIngestResult {
        try checkCommitAllowed(isAuthorized: isAuthorized, isCancelled: isCancelled)
        guard MirageSyncManifestBuilder.isPlainDirectory(stagedDir.path) else {
            throw MirageSyncError.io("Staged wallpaper directory missing or is a symlink")
        }

        // Re-verify tree integrity (no symlinks, safe paths, valid project.json & entry).
        let validated = try validateTree(
            at: stagedDir,
            titleFallback: request.titleFallback,
            isAuthorized: isAuthorized,
            isCancelled: isCancelled
        )
        try checkCommitAllowed(isAuthorized: isAuthorized, isCancelled: isCancelled)
        try verifyLoadable?(stagedDir)
        try checkCommitAllowed(isAuthorized: isAuthorized, isCancelled: isCancelled)
        let fm = FileManager.default

        let useWorkshop = request.sourceKind == .workshop
            && isValidWorkshopID(request.workshopID)
            && request.conflictPolicy != .keepBoth

        if useWorkshop {
            return try ingestLock.withLock {
                try checkCommitAllowed(isAuthorized: isAuthorized, isCancelled: isCancelled)
                try fm.createDirectory(at: managedWorkshopDir, withIntermediateDirectories: true)
                guard MirageSyncManifestBuilder.isPlainDirectory(managedWorkshopDir.path) else {
                    throw MirageSyncError.io("Workshop directory is a symlink")
                }
                let target = managedWorkshopDir.appending(path: request.workshopID, directoryHint: .isDirectory)
                guard !MirageSyncManifestBuilder.isSymbolicLink(target.path) else {
                    throw MirageSyncError.io("Workshop destination is a symlink")
                }
                let existed = fm.fileExists(atPath: target.path)
                if existed, request.conflictPolicy == .skipIfExists {
                    try? fm.removeItem(at: stagedDir)
                    return MirageSyncIngestResult(
                        savedID: request.workshopID,
                        destinationDirectory: target,
                        type: validated.type,
                        title: validated.title,
                        replaced: false,
                        skipped: true,
                        isWorkshop: true
                    )
                }
                if existed {
                    let backup = managedWorkshopDir.appending(
                        path: "\(request.workshopID).previous.\(UUID().uuidString)",
                        directoryHint: .isDirectory
                    )
                    if fm.fileExists(atPath: backup.path) {
                        try? fm.removeItem(at: backup)
                    }
                    try moveDirectory(from: target, to: backup)
                    do {
                        try moveDirectory(from: stagedDir, to: target)
                    } catch {
                        if !fm.fileExists(atPath: target.path), fm.fileExists(atPath: backup.path) {
                            try? moveDirectory(from: backup, to: target)
                        }
                        throw error
                    }
                    try? fm.removeItem(at: backup)
                } else {
                    try moveDirectory(from: stagedDir, to: target)
                }
                return MirageSyncIngestResult(
                    savedID: request.workshopID,
                    destinationDirectory: target,
                    type: validated.type,
                    title: validated.title,
                    replaced: existed,
                    skipped: false,
                    isWorkshop: true
                )
            }
        }

        return try ingestLock.withLock {
            try checkCommitAllowed(isAuthorized: isAuthorized, isCancelled: isCancelled)
            try fm.createDirectory(at: importedDir, withIntermediateDirectories: true)
            guard MirageSyncManifestBuilder.isPlainDirectory(importedDir.path) else {
                throw MirageSyncError.io("Imported directory is a symlink")
            }
            let stem = sanitizeFolderName(validated.title)
            let target = uniqueDestination(named: stem, in: importedDir)
            try moveDirectory(from: stagedDir, to: target)
            return MirageSyncIngestResult(
                savedID: target.lastPathComponent,
                destinationDirectory: target,
                type: validated.type,
                title: validated.title,
                replaced: false,
                skipped: false,
                isWorkshop: false
            )
        }
    }

    static func cleanupAbandonedStages(in stagingRoot: URL, now: Date = Date()) {
        guard MirageSyncManifestBuilder.isPlainDirectory(stagingRoot.path) else { return }
        guard let children = try? FileManager.default.contentsOfDirectory(
            at: stagingRoot,
            includingPropertiesForKeys: [.contentModificationDateKey, .isSymbolicLinkKey],
            options: []
        ) else { return }
        for child in children {
            if MirageSyncManifestBuilder.isSymbolicLink(child.path) { continue }
            let modified = (try? child.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate)
                ?? .distantPast
            let name = child.lastPathComponent
            if name.hasSuffix(".meta.json") {
                let stem = String(name.dropLast(".meta.json".count))
                let pairedDir = stagingRoot.appending(path: stem, directoryHint: .isDirectory)
                if !FileManager.default.fileExists(atPath: pairedDir.path)
                    || now.timeIntervalSince(modified) > staleStageMaxAge {
                    try? FileManager.default.removeItem(at: child)
                }
                continue
            }
            if now.timeIntervalSince(modified) > staleStageMaxAge {
                try? FileManager.default.removeItem(at: child)
                let sidecar = stagingRoot.appending(path: "\(name).meta.json", directoryHint: .notDirectory)
                try? FileManager.default.removeItem(at: sidecar)
            }
        }
    }

    static func synchronizeRevocationBoundary() {
        ingestLock.withLock {}
    }

    private static func checkCommitAllowed(
        isAuthorized: () -> Bool,
        isCancelled: () -> Bool
    ) throws {
        guard isAuthorized() else {
            throw MirageSyncError.authRejected(
                status: MirageSyncProtocol.AuthStatus.failed.rawValue,
                message: L("该设备已从信任列表中移除。")
            )
        }
        if isCancelled() || Task.isCancelled {
            throw MirageSyncError.cancelled
        }
    }

    private struct ValidatedMeta {
        let type: String
        let title: String
    }

    private static func validateTree(
        at root: URL,
        titleFallback: String,
        isAuthorized: () -> Bool,
        isCancelled: () -> Bool
    ) throws -> ValidatedMeta {
        let metadata = MirageSyncManifestBuilder.Metadata(
            transferID: UUID().uuidString,
            wallpaperID: "",
            sourceKind: .local,
            contentRating: "Unknown",
            description: "",
            baked: false,
            dependencyID: "",
            titleOverride: titleFallback.isEmpty ? nil : titleFallback
        )
        let offer: MirageSyncTransferOffer
        do {
            offer = try MirageSyncManifestBuilder.build(
                directory: root,
                metadata: metadata,
                isCancelled: { isCancelled() || !isAuthorized() }
            )
        } catch {
            try checkCommitAllowed(isAuthorized: isAuthorized, isCancelled: isCancelled)
            throw error
        }
        return ValidatedMeta(type: offer.type, title: offer.title)
    }

    static func isValidWorkshopID(_ value: String) -> Bool {
        guard !value.isEmpty, value.count <= 20, value.allSatisfy(\.isNumber),
              let numeric = UInt64(value), numeric > 0 else {
            return false
        }
        return true
    }

    private static func sanitizeFolderName(_ raw: String) -> String {
        let invalid = CharacterSet(charactersIn: "\\/:*?\"<>|\0").union(.controlCharacters)
        let cleaned = raw.components(separatedBy: invalid)
            .joined(separator: "_")
            .trimmingCharacters(in: CharacterSet(charactersIn: ". "))
        let prefix = String(cleaned.prefix(48)).trimmingCharacters(in: CharacterSet(charactersIn: ". "))
        return prefix.isEmpty ? "Wallpaper" : prefix
    }

    private static func uniqueDestination(named base: String, in directory: URL) -> URL {
        let fm = FileManager.default
        var candidate = directory.appending(path: base, directoryHint: .isDirectory)
        var counter = 1
        while fm.fileExists(atPath: candidate.path) {
            candidate = directory.appending(path: "\(base)_\(counter)", directoryHint: .isDirectory)
            counter += 1
        }
        return candidate
    }

    private static func moveDirectory(from source: URL, to destination: URL) throws {
        if Darwin.rename(source.path, destination.path) == 0 {
            return
        }
        let code = errno
        if code == EXDEV {
            try FileManager.default.copyItem(at: source, to: destination)
            try? FileManager.default.removeItem(at: source)
            return
        }
        throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO)
    }
}
