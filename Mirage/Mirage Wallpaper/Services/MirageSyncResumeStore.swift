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

    enum AcquireResult: Equatable, Sendable {
        case acquired(String)
        case alreadyInFlight(String)
    }

    enum ReleaseOutcome: Equatable, Sendable {
        case keepForResume
        case completed
        case aborted
    }

    private static let maxRecords = 256
    private static let ttlSeconds: TimeInterval = MirageSyncLibraryIngestor.staleStageMaxAge

    private let lock = NSLock()
    private let fileURL: URL
    private var records: [Record] = []
    private var inFlightTransferIDs: Set<String> = []

    init(fileURL: URL) {
        self.fileURL = fileURL
        if let data = try? Data(contentsOf: fileURL),
           let decoded = try? JSONDecoder().decode([Record].self, from: data) {
            var deduplicatedByTransferID: [String: Record] = [:]
            for record in decoded where MirageSyncProtocol.isValidTransferID(record.transferID) {
                let canonicalID = MirageSyncProtocol.canonicalTransferID(record.transferID)
                let normalized = Record(
                    peerID: record.peerID,
                    sourceKey: record.sourceKey,
                    manifestFingerprint: record.manifestFingerprint,
                    transferID: canonicalID,
                    updatedAtMs: record.updatedAtMs
                )
                if let existing = deduplicatedByTransferID[canonicalID],
                   existing.updatedAtMs > normalized.updatedAtMs {
                    continue
                }
                deduplicatedByTransferID[canonicalID] = normalized
            }
            self.records = deduplicatedByTransferID.values.sorted { $0.updatedAtMs < $1.updatedAtMs }
        }
    }

    func acquireTransferID(
        peerID: String,
        sourceKey: String,
        manifestFingerprint: String,
        now: Date = Date()
    ) -> AcquireResult {
        lock.withLock {
            let nowMs = Int64(now.timeIntervalSince1970 * 1000)
            pruneExpiredLocked(nowMs: nowMs)

            if let index = records.firstIndex(where: {
                $0.peerID == peerID && $0.manifestFingerprint == manifestFingerprint
            }) {
                let existing = records[index]
                if inFlightTransferIDs.contains(existing.transferID) {
                    return .alreadyInFlight(existing.transferID)
                }
                inFlightTransferIDs.insert(existing.transferID)
                records[index] = Record(
                    peerID: peerID,
                    sourceKey: sourceKey,
                    manifestFingerprint: manifestFingerprint,
                    transferID: existing.transferID,
                    updatedAtMs: nowMs
                )
                try? persistLocked()
                return .acquired(existing.transferID)
            }

            records.removeAll { record in
                record.peerID == peerID
                    && record.sourceKey == sourceKey
                    && !inFlightTransferIDs.contains(record.transferID)
            }

            let transferID = UUID().uuidString.lowercased()
            inFlightTransferIDs.insert(transferID)
            records.append(Record(
                peerID: peerID,
                sourceKey: sourceKey,
                manifestFingerprint: manifestFingerprint,
                transferID: transferID,
                updatedAtMs: nowMs
            ))
            trimOverflowLocked()
            try? persistLocked()
            return .acquired(transferID)
        }
    }

    func resolveTransferID(
        peerID: String,
        sourceKey: String,
        manifestFingerprint: String,
        now: Date = Date()
    ) -> String {
        switch acquireTransferID(
            peerID: peerID,
            sourceKey: sourceKey,
            manifestFingerprint: manifestFingerprint,
            now: now
        ) {
        case .acquired(let id):
            releaseTransferID(id, outcome: .keepForResume)
            return id
        case .alreadyInFlight(let id):
            return id
        }
    }

    func releaseTransferID(_ transferID: String, outcome: ReleaseOutcome) {
        let canonicalID = MirageSyncProtocol.canonicalTransferID(transferID)
        lock.withLock {
            inFlightTransferIDs.remove(canonicalID)
            guard outcome != .keepForResume else { return }
            let before = records.count
            records.removeAll { $0.transferID == canonicalID }
            if records.count != before {
                try? persistLocked()
            }
        }
    }

    func markCompleted(transferID: String) {
        releaseTransferID(transferID, outcome: .completed)
    }

    func markAborted(transferID: String) {
        releaseTransferID(transferID, outcome: .aborted)
    }

    func removePeer(peerID: String) {
        lock.withLock {
            let before = records.count
            records.removeAll { $0.peerID == peerID && !inFlightTransferIDs.contains($0.transferID) }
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

    private func trimOverflowLocked() {
        guard records.count > Self.maxRecords else { return }
        let inFlight = records.filter { inFlightTransferIDs.contains($0.transferID) }
        let idleBudget = max(0, Self.maxRecords - inFlight.count)
        let idle = records
            .filter { !inFlightTransferIDs.contains($0.transferID) }
            .sorted { $0.updatedAtMs > $1.updatedAtMs }
        records = inFlight + Array(idle.prefix(idleBudget))
    }

    private func pruneExpiredLocked(nowMs: Int64) {
        let ttlMs = Int64(Self.ttlSeconds * 1000)
        records.removeAll { record in
            guard !inFlightTransferIDs.contains(record.transferID) else { return false }
            return nowMs - record.updatedAtMs > ttlMs || record.updatedAtMs > nowMs + ttlMs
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
