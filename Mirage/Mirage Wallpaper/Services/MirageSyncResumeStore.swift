//
//  Mirage Wallpaper
//
//  Copyright © 2026 王孝慈. All rights reserved.
//

import Foundation

/// Persists in-progress outgoing `transferID` values keyed by `(peerID, manifestFingerprint)` so
/// interrupted sends reuse the receiver's staging directory for byte-offset resume, while modified
/// manifests automatically allocate a new `transferID`.
final class MirageSyncResumeStore: @unchecked Sendable {
    struct Record: Codable, Equatable, Sendable {
        let peerID: String
        let sourceKey: String
        let manifestFingerprint: String
        let transferID: String
        let updatedAtMs: Int64
    }

    private static let maxRecords = 256
    private static let ttlSeconds: TimeInterval = MirageSyncLibraryIngestor.staleStageMaxAge

    private let lock = NSLock()
    private let fileURL: URL
    private var records: [Record] = []

    init(fileURL: URL) {
        self.fileURL = fileURL
        if let data = try? Data(contentsOf: fileURL),
           let decoded = try? JSONDecoder().decode([Record].self, from: data) {
            self.records = decoded.filter { MirageSyncProtocol.isValidTransferID($0.transferID) }
        }
    }

    func resolveTransferID(
        peerID: String,
        sourceKey: String,
        manifestFingerprint: String,
        now: Date = Date()
    ) -> String {
        lock.withLock {
            let nowMs = Int64(now.timeIntervalSince1970 * 1000)
            pruneExpiredLocked(nowMs: nowMs)

            if let index = records.firstIndex(where: {
                $0.peerID == peerID && $0.manifestFingerprint == manifestFingerprint
            }) {
                let existing = records[index]
                records[index] = Record(
                    peerID: peerID,
                    sourceKey: sourceKey,
                    manifestFingerprint: manifestFingerprint,
                    transferID: existing.transferID,
                    updatedAtMs: nowMs
                )
                try? persistLocked()
                return existing.transferID
            }

            records.removeAll { $0.peerID == peerID && $0.sourceKey == sourceKey }

            let transferID = UUID().uuidString
            records.append(Record(
                peerID: peerID,
                sourceKey: sourceKey,
                manifestFingerprint: manifestFingerprint,
                transferID: transferID,
                updatedAtMs: nowMs
            ))
            if records.count > Self.maxRecords {
                records.sort { $0.updatedAtMs > $1.updatedAtMs }
                records = Array(records.prefix(Self.maxRecords))
            }
            try? persistLocked()
            return transferID
        }
    }

    func markCompleted(transferID: String) {
        remove(transferID: transferID)
    }

    func markAborted(transferID: String) {
        remove(transferID: transferID)
    }

    func removePeer(peerID: String) {
        lock.withLock {
            let before = records.count
            records.removeAll { $0.peerID == peerID }
            if records.count != before {
                try? persistLocked()
            }
        }
    }

    func allRecords() -> [Record] {
        lock.withLock {
            pruneExpiredLocked(nowMs: Int64(Date().timeIntervalSince1970 * 1000))
            return records
        }
    }

    private func remove(transferID: String) {
        lock.withLock {
            let before = records.count
            records.removeAll { $0.transferID == transferID }
            if records.count != before {
                try? persistLocked()
            }
        }
    }

    private func pruneExpiredLocked(nowMs: Int64) {
        let ttlMs = Int64(Self.ttlSeconds * 1000)
        records.removeAll { record in
            nowMs - record.updatedAtMs > ttlMs || record.updatedAtMs > nowMs + ttlMs
        }
    }

    private func persistLocked() throws {
        let directory = fileURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(
            at: directory,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        let data = try JSONEncoder().encode(records)
        try data.write(to: fileURL, options: .atomic)
        try? FileManager.default.setAttributes(
            [.posixPermissions: 0o600],
            ofItemAtPath: fileURL.path
        )
    }
}
