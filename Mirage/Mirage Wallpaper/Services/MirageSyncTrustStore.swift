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

protocol MirageSyncTrustStoreProtocol: AnyObject, Sendable {
    func find(deviceID: String) -> MirageSyncTrustedPeer?
    func save(_ peer: MirageSyncTrustedPeer) throws
    func remove(deviceID: String) throws
    func list() -> [MirageSyncTrustedPeer]
}

// MARK: - File Store

final class MirageSyncFileTrustStore: MirageSyncTrustStoreProtocol, @unchecked Sendable {
    private let lock = NSLock()
    private let fileURL: URL
    private var peers: [String: MirageSyncTrustedPeer] = [:]

    init(fileURL: URL) {
        self.fileURL = fileURL
        if let data = try? Data(contentsOf: fileURL),
           let decoded = try? JSONDecoder().decode([MirageSyncTrustedPeer].self, from: data) {
            for peer in decoded where MirageSyncProtocol.isValidDeviceID(peer.deviceID) {
                peers[peer.deviceID] = peer
            }
        }
    }

    func find(deviceID: String) -> MirageSyncTrustedPeer? {
        lock.withLock { peers[deviceID] }
    }

    func save(_ peer: MirageSyncTrustedPeer) throws {
        guard MirageSyncProtocol.isValidDeviceID(peer.deviceID) else {
            throw MirageSyncError.protocolError("Invalid peer deviceId")
        }
        try lock.withLock {
            peers[peer.deviceID] = peer
            try persistLocked()
        }
    }

    func remove(deviceID: String) throws {
        try lock.withLock {
            peers.removeValue(forKey: deviceID)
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
        case ready(pin: String, generation: UInt64)
        case pinRequired
        case lockedOut
    }

    private struct Throttle {
        var failures = 0
        var nextAllowedNs: UInt64 = 0
        var lockedUntilNs: UInt64 = 0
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

    private var activeQRToken = ""
    private var qrDeadlineNs: UInt64 = 0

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
            activeQRToken = ""
            qrDeadlineNs = 0
        }
    }

    func beginSPAKE2PIN(remoteIP: String) -> SPAKE2PINBeginResult {
        lock.withLock {
            let now = DispatchTime.now().uptimeNanoseconds
            pruneLocked(now: now)
            if globalLockoutUntilNs > now { return .lockedOut }
            let ipKey = "ip:\(remoteIP)"
            if let locked = activeLockouts[ipKey], locked.lockedUntilNs > now { return .lockedOut }
            if let entry = throttles[ipKey], entry.lockedUntilNs > now { return .lockedOut }
            guard isPINOpenLocked(now: now) else { return .pinRequired }
            return .ready(pin: activePIN, generation: pinGeneration)
        }
    }

    func verifyAndConsumeSPAKE2PIN(
        remoteIP: String,
        submittedID: String,
        expectedGeneration: UInt64,
        verifier: () -> Bool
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
            guard isPINOpenLocked(now: now), pinGeneration == expectedGeneration else {
                return .pinRequired
            }
            if verifier() {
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
                lockedOut = true
            } else {
                if entry.failures >= Self.backoffStartFailures {
                    let shift = min(entry.failures - Self.backoffStartFailures, 4)
                    let delayMs = min(500, 50 << shift)
                    entry.nextAllowedNs = now &+ UInt64(delayMs) * 1_000_000
                }
                throttles[key] = entry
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
