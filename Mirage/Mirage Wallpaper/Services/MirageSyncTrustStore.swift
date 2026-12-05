//
//  Mirage Wallpaper
//
//  Copyright © 2026 王孝慈. All rights reserved.
//

import Foundation

// MARK: - Models & Protocol

struct MirageSyncTrustedPeer: Identifiable, Codable, Equatable, Sendable {
    var id: String { deviceID }
    let deviceID: String
    let deviceName: String
    let platform: String
    let fingerprintHex: String
    let pairedAtMs: Int64
    let lastHost: String
    let lastPort: UInt16
    let capabilities: [String]

    private enum CodingKeys: String, CodingKey {
        case deviceID = "deviceId"
        case deviceName
        case platform
        case fingerprintHex
        case pairedAtMs
        case lastHost
        case lastPort
        case capabilities
    }

    init(
        deviceID: String,
        deviceName: String,
        platform: String,
        fingerprintHex: String,
        pairedAtMs: Int64,
        lastHost: String = "",
        lastPort: UInt16 = 0,
        capabilities: [String] = []
    ) {
        self.deviceID = deviceID
        self.deviceName = MirageSyncProtocol.sanitizeDisplay(deviceName, maxCodePoints: 64)
        self.platform = MirageSyncProtocol.sanitizeDisplay(platform, maxCodePoints: 32).lowercased()
        self.fingerprintHex = fingerprintHex.lowercased()
        self.pairedAtMs = pairedAtMs
        self.lastHost = lastHost.trimmingCharacters(in: .whitespacesAndNewlines)
        self.lastPort = lastPort
        self.capabilities = capabilities
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let deviceID = try container.decode(String.self, forKey: .deviceID)
        let deviceName = try container.decodeIfPresent(String.self, forKey: .deviceName) ?? "Mirage"
        let platform = try container.decodeIfPresent(String.self, forKey: .platform) ?? ""
        let fingerprintHex = try container.decode(String.self, forKey: .fingerprintHex)
        let pairedAtMs = try container.decodeIfPresent(Int64.self, forKey: .pairedAtMs) ?? 0
        let lastHost = try container.decodeIfPresent(String.self, forKey: .lastHost) ?? ""
        let lastPort = try container.decodeIfPresent(UInt16.self, forKey: .lastPort) ?? 0
        let capabilities = try container.decodeIfPresent([String].self, forKey: .capabilities) ?? []
        self.init(
            deviceID: deviceID,
            deviceName: deviceName,
            platform: platform,
            fingerprintHex: fingerprintHex,
            pairedAtMs: pairedAtMs,
            lastHost: lastHost,
            lastPort: lastPort,
            capabilities: capabilities
        )
    }

    var platformSymbolName: String {
        MirageSyncProtocol.symbolName(forPlatform: platform)
    }
}

struct MirageSyncDiscoveredPeer: Identifiable, Equatable, Hashable, Sendable {
    var id: String { deviceID.isEmpty ? serviceName : deviceID }
    let serviceName: String
    let deviceID: String
    let name: String
    let platform: String
    let capabilities: [String]
    let host: String
    let port: UInt16

    var platformSymbolName: String {
        MirageSyncProtocol.symbolName(forPlatform: platform)
    }

    func hasCapability(_ capability: MirageSyncProtocol.Capability) -> Bool {
        capabilities.isEmpty || capabilities.contains(capability.rawValue)
    }
}

enum MirageSyncPeerFilter {
    static func onlineTrustedPeers(
        discovered: [MirageSyncDiscoveredPeer],
        verifiedSaved: [MirageSyncDiscoveredPeer] = [],
        trusted: [MirageSyncTrustedPeer]
    ) -> [MirageSyncDiscoveredPeer] {
        let trustedByID = Dictionary(
            trusted.map { ($0.deviceID, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        var seen = Set<String>()
        var result: [MirageSyncDiscoveredPeer] = []

        // 1. Live Bonjour-discovered trusted peers take priority.
        for peer in discovered where !peer.deviceID.isEmpty && trustedByID[peer.deviceID] != nil {
            if seen.insert(peer.deviceID).inserted {
                result.append(peer)
            }
        }

        // 2. Live-verified saved-endpoint trusted peers (e.g. manually paired without Bonjour).
        let sortedVerified = verifiedSaved.sorted { lhs, rhs in
            let order = lhs.name.localizedCaseInsensitiveCompare(rhs.name)
            if order != .orderedSame {
                return order == .orderedAscending
            }
            return lhs.deviceID < rhs.deviceID
        }
        for peer in sortedVerified where !peer.deviceID.isEmpty {
            guard let trustedRecord = trustedByID[peer.deviceID],
                  !trustedRecord.lastHost.isEmpty,
                  trustedRecord.lastPort > 0,
                  peer.host == trustedRecord.lastHost,
                  peer.port == trustedRecord.lastPort,
                  seen.insert(peer.deviceID).inserted else {
                continue
            }
            result.append(MirageSyncDiscoveredPeer(
                serviceName: "saved-\(trustedRecord.deviceID)",
                deviceID: trustedRecord.deviceID,
                name: trustedRecord.deviceName,
                platform: trustedRecord.platform,
                capabilities: trustedRecord.capabilities.isEmpty ? peer.capabilities : trustedRecord.capabilities,
                host: trustedRecord.lastHost,
                port: trustedRecord.lastPort
            ))
        }
        return result
    }

    static func shouldEvictVerifiedPeer(
        for error: Error,
        didStartConnect: Bool,
        connectedToPeer: Bool
    ) -> Bool {
        if case MirageSyncError.cancelled = error {
            return false
        }
        if case MirageSyncError.authRejected = error {
            return true
        }
        if case MirageSyncError.transferFailed(let code, _) = error,
           code == MirageSyncProtocol.ErrorCode.authFailed.rawValue
            || code == MirageSyncProtocol.ErrorCode.pinRequired.rawValue {
            return true
        }
        guard didStartConnect, !connectedToPeer else {
            return false
        }
        switch error {
        case is POSIXError,
             MirageSyncError.io,
             MirageSyncError.protocolError:
            return true
        default:
            return false
        }
    }
}

protocol MirageSyncTrustStoreProtocol: AnyObject, Sendable {
    func find(deviceID: String) -> MirageSyncTrustedPeer?
    func save(_ peer: MirageSyncTrustedPeer) throws
    func remove(deviceID: String) throws
    func list() -> [MirageSyncTrustedPeer]
    func findWithGeneration(deviceID: String) -> (peer: MirageSyncTrustedPeer, generation: UInt64)?
    @discardableResult
    func saveTrustedPeer(_ peer: MirageSyncTrustedPeer) throws -> UInt64
    func updateIfTrusted(
        _ peer: MirageSyncTrustedPeer,
        expectedFingerprintHex: String,
        expectedGeneration: UInt64
    ) throws -> Bool
    func isTrusted(deviceID: String, fingerprintHex: String, generation: UInt64) -> Bool
}

extension MirageSyncTrustStoreProtocol {
    func findWithGeneration(deviceID: String) -> (peer: MirageSyncTrustedPeer, generation: UInt64)? {
        find(deviceID: deviceID).map { ($0, 1) }
    }

    @discardableResult
    func saveTrustedPeer(_ peer: MirageSyncTrustedPeer) throws -> UInt64 {
        try save(peer)
        return 1
    }

    func updateIfTrusted(
        _ peer: MirageSyncTrustedPeer,
        expectedFingerprintHex: String,
        expectedGeneration: UInt64
    ) throws -> Bool {
        _ = expectedGeneration
        guard let existing = find(deviceID: peer.deviceID),
              MirageSyncCrypto.constantTimeEquals(existing.fingerprintHex, expectedFingerprintHex),
              MirageSyncCrypto.constantTimeEquals(existing.fingerprintHex, peer.fingerprintHex) else {
            return false
        }
        try save(peer)
        return true
    }

    func isTrusted(deviceID: String, fingerprintHex: String, generation: UInt64) -> Bool {
        _ = generation
        guard let existing = find(deviceID: deviceID) else { return false }
        return MirageSyncCrypto.constantTimeEquals(existing.fingerprintHex, fingerprintHex)
    }
}

// MARK: - File Store

final class MirageSyncFileTrustStore: MirageSyncTrustStoreProtocol, @unchecked Sendable {
    private let lock = NSLock()
    private let fileURL: URL
    private var peers: [String: MirageSyncTrustedPeer] = [:]
    private var generations: [String: UInt64] = [:]
    private var nextGeneration: UInt64 = 1

    init(fileURL: URL) {
        self.fileURL = fileURL
        if let data = try? Data(contentsOf: fileURL),
           let decoded = try? JSONDecoder().decode([MirageSyncTrustedPeer].self, from: data) {
            for peer in decoded where MirageSyncProtocol.isValidDeviceID(peer.deviceID) {
                peers[peer.deviceID] = peer
                generations[peer.deviceID] = nextGeneration
                nextGeneration &+= 1
            }
        }
    }

    func find(deviceID: String) -> MirageSyncTrustedPeer? {
        lock.withLock { peers[deviceID] }
    }

    func findWithGeneration(deviceID: String) -> (peer: MirageSyncTrustedPeer, generation: UInt64)? {
        lock.withLock {
            guard let peer = peers[deviceID], let gen = generations[deviceID] else { return nil }
            return (peer, gen)
        }
    }

    func save(_ peer: MirageSyncTrustedPeer) throws {
        _ = try saveTrustedPeer(peer)
    }

    @discardableResult
    func saveTrustedPeer(_ peer: MirageSyncTrustedPeer) throws -> UInt64 {
        guard MirageSyncProtocol.isValidDeviceID(peer.deviceID) else {
            throw MirageSyncError.protocolError("Invalid peer deviceId")
        }
        return try lock.withLock {
            let gen = max(1, nextGeneration)
            nextGeneration = gen &+ 1
            if nextGeneration == 0 { nextGeneration = 1 }
            peers[peer.deviceID] = peer
            generations[peer.deviceID] = gen
            try persistLocked()
            return gen
        }
    }

    func updateIfTrusted(
        _ peer: MirageSyncTrustedPeer,
        expectedFingerprintHex: String,
        expectedGeneration: UInt64
    ) throws -> Bool {
        guard MirageSyncProtocol.isValidDeviceID(peer.deviceID) else {
            throw MirageSyncError.protocolError("Invalid peer deviceId")
        }
        return try lock.withLock {
            guard let existing = peers[peer.deviceID],
                  let currentGen = generations[peer.deviceID],
                  currentGen == expectedGeneration,
                  MirageSyncCrypto.constantTimeEquals(existing.fingerprintHex, expectedFingerprintHex),
                  MirageSyncCrypto.constantTimeEquals(existing.fingerprintHex, peer.fingerprintHex) else {
                return false
            }
            if existing != peer {
                peers[peer.deviceID] = peer
                try persistLocked()
            }
            return true
        }
    }

    func isTrusted(deviceID: String, fingerprintHex: String, generation: UInt64) -> Bool {
        lock.withLock {
            guard let existing = peers[deviceID],
                  let currentGen = generations[deviceID] else {
                return false
            }
            if generation != 0 && currentGen != generation {
                return false
            }
            return MirageSyncCrypto.constantTimeEquals(existing.fingerprintHex, fingerprintHex)
        }
    }

    func remove(deviceID: String) throws {
        try lock.withLock {
            peers.removeValue(forKey: deviceID)
            generations.removeValue(forKey: deviceID)
            nextGeneration &+= 1
            if nextGeneration == 0 { nextGeneration = 1 }
            try persistLocked()
        }
    }

    func list() -> [MirageSyncTrustedPeer] {
        lock.withLock {
            peers.values.sorted {
                $0.deviceName.localizedCaseInsensitiveCompare($1.deviceName) == .orderedAscending
            }
        }
    }

    private func persistLocked() throws {
        let directory = fileURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(
            at: directory,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        let sorted = peers.values.sorted { $0.deviceID < $1.deviceID }
        let data = try JSONEncoder().encode(sorted)
        try data.write(to: fileURL, options: .atomic)
        try? FileManager.default.setAttributes(
            [.posixPermissions: 0o600],
            ofItemAtPath: fileURL.path
        )
    }
}

// MARK: - Pairing Gate & Throttling

/// Thread-safe single-use 6-digit PIN / QR token window with per-IP & global brute-force lockout.
final class MirageSyncPairingGate: @unchecked Sendable {
    enum VerifyStatus: Sendable {
        case ok
        case pinRequired
        case failed
        case lockedOut
    }

    enum SPAKE2PINBeginResult: Sendable {
        case ready(pin: String, generation: UInt64, attemptID: UInt64)
        case pinRequired
        case lockedOut
    }

    private struct Throttle {
        var failures = 0
        var nextAllowedNs: UInt64 = 0
        var lockedUntilNs: UInt64 = 0
    }

    private struct PendingSPAKE2Attempt {
        let id: UInt64
        let remoteIP: String
        let generation: UInt64
        let triggeredIPLockout: Bool
        let triggeredGlobalLockout: Bool
        let globalWindowStartNs: UInt64
    }

    private static let backoffStartFailures = 3
    private static let lockoutFailures = 5
    private static let globalFailureLimit = 32
    private static let maxThrottles = 256
    private static let maxLockouts = 1024
    private static let maxBackoffWaitNs: UInt64 = 500_000_000
    private static let lockoutNs: UInt64 = 10 * 60 * 1_000_000_000

    private let lock = NSLock()
    private var throttles: [String: Throttle] = [:]
    private var activeLockouts: [String: Throttle] = [:]
    private var globalWindowStartNs: UInt64 = 0
    private var globalFailures = 0
    private var globalLockoutUntilNs: UInt64 = 0

    private var activePIN = ""
    private var pinDeadlineNs: UInt64 = 0
    private var pinFailures = 0
    private var pinGeneration: UInt64 = 0
    private var pendingSPAKE2Attempts: [UInt64: PendingSPAKE2Attempt] = [:]
    private var nextAttemptID: UInt64 = 1

    private var activeQRToken = ""
    private var qrDeadlineNs: UInt64 = 0

    func isPINOpen() -> Bool {
        lock.withLock {
            isPINAvailableForNewAttemptLocked(now: DispatchTime.now().uptimeNanoseconds)
        }
    }

    @discardableResult
    func openPINWindow(ttlMs: UInt64 = 300_000) -> String {
        lock.withLock {
            let now = DispatchTime.now().uptimeNanoseconds
            var next: String
            repeat {
                next = MirageSyncCrypto.randomPIN6()
            } while next == activePIN
            activePIN = next
            pinDeadlineNs = now &+ max(1_000, ttlMs) * 1_000_000
            pinFailures = 0
            pinGeneration &+= 1
            pendingSPAKE2Attempts.removeAll()
            globalFailures = 0
            globalWindowStartNs = 0
            globalLockoutUntilNs = 0
            return next
        }
    }

    @discardableResult
    func openQRWindow(ttlMs: UInt64 = 300_000) -> String {
        lock.withLock {
            let now = DispatchTime.now().uptimeNanoseconds
            activeQRToken = MirageSyncCrypto.randomQRToken()
            qrDeadlineNs = now &+ max(1_000, ttlMs) * 1_000_000
            return activeQRToken
        }
    }

    func closePairingWindows() {
        lock.withLock {
            activePIN = ""
            pinDeadlineNs = 0
            pinGeneration &+= 1
            pendingSPAKE2Attempts.removeAll()
            activeQRToken = ""
            qrDeadlineNs = 0
        }
    }

    /// Pre-charges an IP + PIN attempt before returning the active PIN so emitting
    /// password-dependent SPAKE2 `SERVER_HELLO` messages cannot bypass the 5-attempt budget via
    /// disconnects, drops, or timeouts.
    func beginSPAKE2PIN(remoteIP: String) -> SPAKE2PINBeginResult {
        let initialWait: UInt64? = lock.withLock { () -> UInt64? in
            let now = DispatchTime.now().uptimeNanoseconds
            pruneLocked(now: now)
            if isIPLockedOutLocked(remoteIP, now: now) {
                return nil
            }
            if let entry = throttles["ip:\(remoteIP)"], entry.nextAllowedNs > now {
                return min(entry.nextAllowedNs - now, Self.maxBackoffWaitNs)
            }
            return 0
        }
        guard let initialWait else {
            return .lockedOut
        }
        if initialWait > 0 {
            Thread.sleep(forTimeInterval: TimeInterval(initialWait) / 1_000_000_000.0)
        }

        return lock.withLock {
            let now = DispatchTime.now().uptimeNanoseconds
            pruneLocked(now: now)
            if isIPLockedOutLocked(remoteIP, now: now) {
                return .lockedOut
            }
            guard isPINAvailableForNewAttemptLocked(now: now) else {
                return .pinRequired
            }

            pinFailures += 1

            let hadGlobalLock = globalLockoutUntilNs > now
            if globalWindowStartNs == 0 || now &- globalWindowStartNs >= Self.lockoutNs {
                globalWindowStartNs = now
                globalFailures = 0
            }
            globalFailures += 1
            var triggeredGlobalLockout = false
            if globalFailures >= Self.globalFailureLimit {
                globalLockoutUntilNs = now &+ Self.lockoutNs
                triggeredGlobalLockout = !hadGlobalLock
            }

            let ipKey = "ip:\(remoteIP)"
            let triggeredIPLockout = chargeSingleThrottleLocked(key: ipKey, now: now)
            triggeredGlobalLockout = triggeredGlobalLockout || (!hadGlobalLock && globalLockoutUntilNs > now)

            let attemptID = max(1, nextAttemptID)
            nextAttemptID = attemptID &+ 1
            if nextAttemptID == 0 { nextAttemptID = 1 }
            pendingSPAKE2Attempts[attemptID] = PendingSPAKE2Attempt(
                id: attemptID,
                remoteIP: remoteIP,
                generation: pinGeneration,
                triggeredIPLockout: triggeredIPLockout,
                triggeredGlobalLockout: triggeredGlobalLockout,
                globalWindowStartNs: globalWindowStartNs
            )
            return .ready(pin: activePIN, generation: pinGeneration, attemptID: attemptID)
        }
    }

    func completeSPAKE2PIN(
        attemptID: UInt64,
        remoteIP: String,
        submittedID: String,
        expectedGeneration: UInt64,
        verifier: () -> Bool
    ) -> VerifyStatus {
        _ = submittedID
        return lock.withLock {
            guard let attempt = pendingSPAKE2Attempts.removeValue(forKey: attemptID) else {
                return .pinRequired
            }
            let now = DispatchTime.now().uptimeNanoseconds
            pruneLocked(now: now)
            guard attempt.generation == pinGeneration,
                  expectedGeneration == pinGeneration,
                  !activePIN.isEmpty,
                  pinDeadlineNs > now else {
                finalizeExhaustedPINIfNeededLocked()
                return .pinRequired
            }

            if verifier() {
                activePIN = ""
                pinDeadlineNs = 0
                pinFailures = 0
                pinGeneration &+= 1
                pendingSPAKE2Attempts.removeAll()

                if globalWindowStartNs == attempt.globalWindowStartNs && globalFailures > 0 {
                    globalFailures -= 1
                }
                if attempt.triggeredGlobalLockout && globalFailures < Self.globalFailureLimit {
                    globalLockoutUntilNs = 0
                }
                let ipKey = "ip:\(remoteIP)"
                if attempt.triggeredIPLockout || activeLockouts[ipKey] == nil {
                    activeLockouts.removeValue(forKey: ipKey)
                    throttles.removeValue(forKey: ipKey)
                }
                return .ok
            }

            finalizeExhaustedPINIfNeededLocked()
            return (attempt.triggeredIPLockout || attempt.triggeredGlobalLockout) ? .lockedOut : .failed
        }
    }

    func abandonSPAKE2Attempt(attemptID: UInt64) {
        lock.withLock {
            guard pendingSPAKE2Attempts.removeValue(forKey: attemptID) != nil else { return }
            finalizeExhaustedPINIfNeededLocked()
        }
    }

    func isIPLockedOut(_ remoteIP: String) -> Bool {
        lock.withLock {
            let now = DispatchTime.now().uptimeNanoseconds
            pruneLocked(now: now)
            if globalLockoutUntilNs > now { return true }
            let key = "ip:\(remoteIP)"
            if let locked = activeLockouts[key], locked.lockedUntilNs > now { return true }
            if let entry = throttles[key], entry.lockedUntilNs > now { return true }
            return false
        }
    }

    func verifyAndConsume(
        remoteIP: String,
        submittedID: String,
        mode: MirageSyncProtocol.AuthMode,
        verifier: (String) throws -> Bool
    ) -> VerifyStatus {
        let initialCheck: UInt64 = lock.withLock {
            let now0 = DispatchTime.now().uptimeNanoseconds
            return checkThrottleLocked(remoteIP: remoteIP, submittedID: submittedID, now: now0)
        }
        if initialCheck == UInt64.max {
            return .lockedOut
        }
        let waitNs = min(initialCheck, Self.maxBackoffWaitNs)
        if waitNs > 0 {
            Thread.sleep(forTimeInterval: TimeInterval(waitNs) / 1_000_000_000.0)
        }

        return lock.withLock {
            let now = DispatchTime.now().uptimeNanoseconds
            if checkThrottleLocked(remoteIP: remoteIP, submittedID: submittedID, now: now) == UInt64.max {
                return .lockedOut
            }

            switch mode {
            case .pin:
                guard isPINOpenLocked(now: now) else { return .pinRequired }
                let ok = (try? verifier(activePIN)) ?? false
                if ok {
                    activePIN = ""
                    pinDeadlineNs = 0
                    pinFailures = 0
                    pinGeneration &+= 1
                    clearThrottleLocked(remoteIP: remoteIP, submittedID: submittedID)
                    return .ok
                }
                pinFailures += 1
                if pinFailures >= Self.lockoutFailures {
                    activePIN = ""
                    pinDeadlineNs = 0
                    pinGeneration &+= 1
                }
                let locked = recordFailureLocked(remoteIP: remoteIP, submittedID: submittedID, now: now)
                return locked ? .lockedOut : .failed

            case .qr:
                guard isQROpenLocked(now: now) else { return .pinRequired }
                let ok = (try? verifier(activeQRToken)) ?? false
                if ok {
                    activeQRToken = ""
                    qrDeadlineNs = 0
                    clearThrottleLocked(remoteIP: remoteIP, submittedID: submittedID)
                    return .ok
                }
                let locked = recordFailureLocked(remoteIP: remoteIP, submittedID: submittedID, now: now)
                return locked ? .lockedOut : .failed

            case .trusted:
                let locked = recordFailureLocked(remoteIP: remoteIP, submittedID: submittedID, now: now)
                return locked ? .lockedOut : .failed
            }
        }
    }

    func recordTrustedAuthFailure(remoteIP: String, submittedID: String) -> VerifyStatus {
        lock.withLock {
            let now = DispatchTime.now().uptimeNanoseconds
            let locked = recordFailureLocked(remoteIP: remoteIP, submittedID: submittedID, now: now)
            return locked ? .lockedOut : .failed
        }
    }

    func clearThrottle(remoteIP: String, submittedID: String) {
        lock.withLock {
            clearThrottleLocked(remoteIP: remoteIP, submittedID: submittedID)
        }
    }

    private func isPINOpenLocked(now: UInt64) -> Bool {
        !activePIN.isEmpty && pinDeadlineNs > now
    }

    private func isPINAvailableForNewAttemptLocked(now: UInt64) -> Bool {
        isPINOpenLocked(now: now) && pinFailures < Self.lockoutFailures
    }

    private func isIPLockedOutLocked(_ remoteIP: String, now: UInt64) -> Bool {
        if globalLockoutUntilNs > now { return true }
        let key = "ip:\(remoteIP)"
        if let locked = activeLockouts[key], locked.lockedUntilNs > now { return true }
        if let entry = throttles[key], entry.lockedUntilNs > now { return true }
        return false
    }

    private func finalizeExhaustedPINIfNeededLocked() {
        if pinFailures >= Self.lockoutFailures && pendingSPAKE2Attempts.isEmpty && !activePIN.isEmpty {
            activePIN = ""
            pinDeadlineNs = 0
            pinGeneration &+= 1
        }
    }

    private func chargeSingleThrottleLocked(key: String, now: UInt64) -> Bool {
        var entry = activeLockouts[key] ?? throttles[key] ?? Throttle()
        if entry.lockedUntilNs > 0 && entry.lockedUntilNs <= now {
            entry.failures = 0
            entry.lockedUntilNs = 0
            activeLockouts.removeValue(forKey: key)
        }
        entry.failures += 1
        if entry.failures >= Self.lockoutFailures {
            entry.lockedUntilNs = now &+ Self.lockoutNs
            throttles.removeValue(forKey: key)
            if activeLockouts.count < Self.maxLockouts {
                activeLockouts[key] = entry
            } else {
                globalLockoutUntilNs = now &+ Self.lockoutNs
            }
            return true
        }
        if entry.failures >= Self.backoffStartFailures {
            let shift = min(entry.failures - Self.backoffStartFailures, 4)
            let delayMs = min(500, 50 << shift)
            entry.nextAllowedNs = now &+ UInt64(delayMs) * 1_000_000
        }
        throttles[key] = entry
        return false
    }

    private func isQROpenLocked(now: UInt64) -> Bool {
        !activeQRToken.isEmpty && qrDeadlineNs > now
    }

    private func checkThrottleLocked(remoteIP: String, submittedID: String, now: UInt64) -> UInt64 {
        pruneLocked(now: now)
        if globalLockoutUntilNs > now { return UInt64.max }
        var wait: UInt64 = 0
        for key in ["ip:\(remoteIP)", "pair:\(remoteIP)|\(submittedID)"] {
            if let locked = activeLockouts[key], locked.lockedUntilNs > now { return UInt64.max }
            if let entry = throttles[key] {
                if entry.lockedUntilNs > now { return UInt64.max }
                if entry.nextAllowedNs > now {
                    wait = max(wait, entry.nextAllowedNs - now)
                }
            }
        }
        return wait
    }

    private func recordFailureLocked(remoteIP: String, submittedID: String, now: UInt64) -> Bool {
        pruneLocked(now: now)
        var lockedOut = false
        if globalWindowStartNs == 0 || now &- globalWindowStartNs >= Self.lockoutNs {
            globalWindowStartNs = now
            globalFailures = 0
        }
        globalFailures += 1
        if globalFailures >= Self.globalFailureLimit {
            globalLockoutUntilNs = now &+ Self.lockoutNs
            lockedOut = true
        }
        for key in ["ip:\(remoteIP)", "pair:\(remoteIP)|\(submittedID)"] {
            if chargeSingleThrottleLocked(key: key, now: now) {
                lockedOut = true
            }
        }
        return lockedOut
    }

    private func clearThrottleLocked(remoteIP: String, submittedID: String) {
        let pairKey = "pair:\(remoteIP)|\(submittedID)"
        guard let pairEntry = throttles.removeValue(forKey: pairKey), pairEntry.failures > 0 else { return }
        let ipKey = "ip:\(remoteIP)"
        guard activeLockouts[ipKey] == nil,
              var ipEntry = throttles[ipKey],
              ipEntry.lockedUntilNs == 0 else {
            return
        }
        ipEntry.failures -= pairEntry.failures
        if ipEntry.failures <= 0 {
            throttles.removeValue(forKey: ipKey)
        } else {
            throttles[ipKey] = ipEntry
        }
    }

    private func pruneLocked(now: UInt64) {
        if !activeLockouts.isEmpty {
            let expiredLockouts = activeLockouts.compactMap { key, value in
                value.lockedUntilNs <= now ? key : nil
            }
            for key in expiredLockouts {
                activeLockouts.removeValue(forKey: key)
            }
        }
        guard throttles.count >= Self.maxThrottles else { return }
        let neededRemovals = throttles.count - Self.maxThrottles + 1
        var evictable: [String] = []
        evictable.reserveCapacity(neededRemovals)
        for (key, value) in throttles
        where (value.lockedUntilNs == 0 || value.lockedUntilNs <= now) && value.nextAllowedNs <= now {
            evictable.append(key)
            if evictable.count >= neededRemovals { break }
        }
        for key in evictable {
            throttles.removeValue(forKey: key)
        }
    }
}
