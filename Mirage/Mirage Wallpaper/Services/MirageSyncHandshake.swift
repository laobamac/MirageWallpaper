//
//  Mirage Wallpaper
//
//  Copyright © 2026 王孝慈. All rights reserved.
//

import CryptoKit
import Darwin
import Foundation

// MARK: - Types

struct MirageSyncLocalIdentity: Sendable {
    let deviceID: String
    let deviceName: String
    let platform: String
    let appVersion: String
    let capabilities: [MirageSyncProtocol.Capability]
    let signingKey: P256.Signing.PrivateKey

    var publicKeyX963: Data {
        signingKey.publicKey.x963Representation
    }

    var fingerprintHex: String {
        MirageSyncCrypto.fingerprintHex(publicKeyX963)
    }

    var capabilityWireStrings: [String] {
        capabilities.map(\.rawValue)
    }
}

struct MirageSyncClientAuthConfig: Sendable {
    let mode: MirageSyncProtocol.AuthMode
    let secret: String?
    let expectedServerDeviceID: String?
    let expectedServerFingerprint: String?

    static func trusted(
        expectedServerDeviceID: String? = nil,
        expectedServerFingerprint: String? = nil
    ) -> MirageSyncClientAuthConfig {
        MirageSyncClientAuthConfig(
            mode: .trusted,
            secret: nil,
            expectedServerDeviceID: expectedServerDeviceID,
            expectedServerFingerprint: expectedServerFingerprint?.lowercased()
        )
    }

    static func pin(_ pin: String) -> MirageSyncClientAuthConfig {
        MirageSyncClientAuthConfig(
            mode: .pin,
            secret: pin,
            expectedServerDeviceID: nil,
            expectedServerFingerprint: nil
        )
    }

    static func qr(token: String, expectedServerFingerprint: String) -> MirageSyncClientAuthConfig {
        MirageSyncClientAuthConfig(
            mode: .qr,
            secret: token,
            expectedServerDeviceID: nil,
            expectedServerFingerprint: expectedServerFingerprint.lowercased()
        )
    }
}

final class MirageSyncSession: @unchecked Sendable {
    let socket: Int32
    let transport: MirageSyncTransport
    let localIdentity: MirageSyncLocalIdentity
    let remotePeer: MirageSyncPeerInfo
    let safetyCode: String
    let initiatedByLocal: Bool

    private let closeLock = NSLock()
    private var closed = false

    init(
        socket: Int32,
        transport: MirageSyncTransport,
        localIdentity: MirageSyncLocalIdentity,
        remotePeer: MirageSyncPeerInfo,
        safetyCode: String,
        initiatedByLocal: Bool
    ) {
        self.socket = socket
        self.transport = transport
        self.localIdentity = localIdentity
        self.remotePeer = remotePeer
        self.safetyCode = safetyCode
        self.initiatedByLocal = initiatedByLocal
    }

    deinit {
        close()
    }

    var isClosed: Bool {
        closeLock.withLock { closed }
    }

    func close() {
        let shouldClose = closeLock.withLock { () -> Bool in
            guard !closed else { return false }
            closed = true
            return true
        }
        guard shouldClose else { return }
        Darwin.shutdown(socket, SHUT_RDWR)
        Darwin.close(socket)
    }
}

enum MirageSyncHandshake {
    private static let nonceBytes = 32

    // MARK: - Client Handshake

    static func handshakeAsClient(
        socket: Int32,
        local: MirageSyncLocalIdentity,
        auth: MirageSyncClientAuthConfig,
        trustStore: MirageSyncTrustStoreProtocol,
        remoteHost: String = "",
        remotePort: UInt16 = 0,
        timeoutSeconds: TimeInterval = 15
    ) throws -> MirageSyncSession {
        let transport = MirageSyncTransport(socket: socket)
        try transport.setReadTimeout(seconds: timeoutSeconds)
        try transport.exchangeMagic()

        let clientEph = MirageSyncCrypto.generateEphemeralKey()
        let clientNonce = MirageSyncCrypto.randomBytes(nonceBytes)
        let clientHelloDict: [String: Any] = [
            "version": MirageSyncProtocol.version,
            "ephemeralPub": clientEph.publicKey.x963Representation.base64EncodedString(),
            "clientNonce": clientNonce.base64EncodedString(),
        ]
        let rawClientHello = try JSONSerialization.data(withJSONObject: clientHelloDict)
        try transport.writePlainFrame(type: .clientHello, payload: rawClientHello)

        let serverHelloFrame = try transport.readPlainFrame(maximum: MirageSyncProtocol.maxHandshakeFrame)
        guard serverHelloFrame.type == .serverHello else {
            throw MirageSyncError.protocolError("Expected SERVER_HELLO frame")
        }
        let serverHello = try serverHelloFrame.jsonDictionary()
        guard MirageSyncProtocol.int64Value(serverHello["version"]) == Int64(MirageSyncProtocol.version) else {
            throw MirageSyncError.authRejected(
                status: MirageSyncProtocol.AuthStatus.versionMismatch.rawValue,
                message: ""
            )
        }
        guard let serverEphB64 = MirageSyncProtocol.nonNullString(serverHello["ephemeralPub"]),
              let serverEphData = Data(base64Encoded: serverEphB64),
              let serverNonceB64 = MirageSyncProtocol.nonNullString(serverHello["serverNonce"]),
              let serverNonce = Data(base64Encoded: serverNonceB64),
              serverNonce.count == nonceBytes else {
            throw MirageSyncError.protocolError("Invalid SERVER_HELLO fields")
        }

        let serverEph = try MirageSyncCrypto.decodeEphemeralPublicKey(serverEphData)
        let sharedSecret = try MirageSyncCrypto.ecdh(localPrivate: clientEph, remotePublic: serverEph)
        let keys = MirageSyncCrypto.deriveSessionKeys(
            sharedSecret: sharedSecret,
            clientNonce: clientNonce,
            serverNonce: serverNonce,
            rawClientHello: rawClientHello,
            rawServerHello: serverHelloFrame.payload
        )
        try transport.enableEncryption(sendKey: keys.c2sKey, recvKey: keys.s2cKey)

        let localPubX963 = local.publicKeyX963
        let localFingerprint = MirageSyncCrypto.fingerprintHex(localPubX963)
        let clientSignature = try MirageSyncCrypto.signDER(
            privateKey: local.signingKey,
            message: MirageSyncCrypto.clientIdentityMessage(
                authBinding: keys.authBinding,
                deviceID: local.deviceID
            )
        )

        var clientAuth: [String: Any] = [
            "deviceId": local.deviceID,
            "deviceName": local.deviceName,
            "platform": local.platform,
            "appVersion": local.appVersion,
            "capabilities": local.capabilityWireStrings,
            "identityPub": localPubX963.base64EncodedString(),
            "identitySig": clientSignature.base64EncodedString(),
            "authMode": auth.mode.rawValue,
        ]

        var pairingKey: Data?
        if auth.mode != .trusted {
            guard let secret = auth.secret, !secret.isEmpty else {
                throw MirageSyncError.authRejected(
                    status: MirageSyncProtocol.AuthStatus.failed.rawValue,
                    message: L("缺少配对密钥")
                )
            }
            let derived = try MirageSyncCrypto.derivePairingKey(secret: secret, authBinding: keys.authBinding)
            pairingKey = derived
            let proof = MirageSyncCrypto.computeClientPairingProof(
                pairingKey: derived,
                authBinding: keys.authBinding,
                clientFingerprintHex: localFingerprint
            )
            clientAuth["pairingProof"] = proof.base64EncodedString()
        }
        try transport.writeJSON(type: .clientAuth, object: clientAuth)

        let serverAuthFrame = try transport.readFrameExpecting(.serverAuth)
        let serverAuth = try serverAuthFrame.jsonDictionary()
        let statusRaw = MirageSyncProtocol.nonNullString(serverAuth["status"]) ?? ""
        let serverMessage = MirageSyncProtocol.nonNullString(serverAuth["message"]) ?? ""
        guard statusRaw == MirageSyncProtocol.AuthStatus.ok.rawValue else {
            let rejectMessage = serverMessage == "Untrusted peer identity key"
                ? L("对方设备密钥已变更，请移除旧信任记录后重新配对。")
                : ""
            throw MirageSyncError.authRejected(status: statusRaw, message: rejectMessage)
        }

        let serverID = MirageSyncProtocol.nonNullString(serverAuth["deviceId"]) ?? ""
        let serverPeer = try parseAndVerifyPeer(
            authDict: serverAuth,
            signedMessage: MirageSyncCrypto.serverIdentityMessage(
                authBinding: keys.authBinding,
                deviceID: serverID
            )
        )

        if let expectedID = auth.expectedServerDeviceID, !expectedID.isEmpty, expectedID != serverPeer.deviceID {
            throw MirageSyncError.authRejected(
                status: MirageSyncProtocol.AuthStatus.failed.rawValue,
                message: L("对端设备标识不匹配")
            )
        }
        if let expectedFP = auth.expectedServerFingerprint, !expectedFP.isEmpty,
           !MirageSyncCrypto.constantTimeEquals(expectedFP, serverPeer.fingerprintHex) {
            throw MirageSyncError.authRejected(
                status: MirageSyncProtocol.AuthStatus.failed.rawValue,
                message: L("对端设备公钥指纹不匹配")
            )
        }

        if auth.mode == .trusted {
            guard let trusted = trustStore.find(deviceID: serverPeer.deviceID) else {
                throw MirageSyncError.authRejected(
                    status: MirageSyncProtocol.AuthStatus.pinRequired.rawValue,
                    message: ""
                )
            }
            guard MirageSyncCrypto.constantTimeEquals(trusted.fingerprintHex, serverPeer.fingerprintHex) else {
                throw MirageSyncError.authRejected(
                    status: MirageSyncProtocol.AuthStatus.failed.rawValue,
                    message: L("对方设备密钥已变更，请移除旧信任记录后重新配对。")
                )
            }
            try saveTrustedPeer(
                serverPeer,
                into: trustStore,
                host: remoteHost,
                port: remotePort
            )
        } else {
            guard let pairingKey,
                  let proofStr = MirageSyncProtocol.nonNullString(serverAuth["pairingProof"]),
                  !proofStr.isEmpty,
                  let serverProof = Data(base64Encoded: proofStr) else {
                throw MirageSyncError.authRejected(
                    status: MirageSyncProtocol.AuthStatus.failed.rawValue,
                    message: ""
                )
            }
            let expectedProof = MirageSyncCrypto.computeServerPairingProof(
                pairingKey: pairingKey,
                authBinding: keys.authBinding,
                serverFingerprintHex: serverPeer.fingerprintHex
            )
            guard MirageSyncCrypto.constantTimeEquals(serverProof, expectedProof) else {
                throw MirageSyncError.authRejected(
                    status: MirageSyncProtocol.AuthStatus.failed.rawValue,
                    message: ""
                )
            }
            try saveTrustedPeer(
                serverPeer,
                into: trustStore,
                host: remoteHost,
                port: remotePort
            )
        }

        try transport.setReadTimeout(seconds: 0)
        return MirageSyncSession(
            socket: socket,
            transport: transport,
            localIdentity: local,
            remotePeer: serverPeer,
            safetyCode: keys.safetyCode,
            initiatedByLocal: true
        )
    }

    // MARK: - Server Handshake

    static func handshakeAsServer(
        socket: Int32,
        remoteIP: String,
        local: MirageSyncLocalIdentity,
        trustStore: MirageSyncTrustStoreProtocol,
        gate: MirageSyncPairingGate,
        timeoutSeconds: TimeInterval = 15
    ) throws -> MirageSyncSession {
        if gate.isIPLockedOut(remoteIP) {
            throw MirageSyncError.authRejected(
                status: MirageSyncProtocol.AuthStatus.lockedOut.rawValue,
                message: ""
            )
        }
        let transport = MirageSyncTransport(socket: socket)
        try transport.setReadTimeout(seconds: timeoutSeconds)
        try transport.exchangeMagic()

        let clientHelloFrame = try transport.readPlainFrame(maximum: MirageSyncProtocol.maxHandshakeFrame)
        guard clientHelloFrame.type == .clientHello else {
            throw MirageSyncError.protocolError("Expected CLIENT_HELLO frame")
        }
        let clientHello = try clientHelloFrame.jsonDictionary()
        guard MirageSyncProtocol.int64Value(clientHello["version"]) == Int64(MirageSyncProtocol.version) else {
            throw MirageSyncError.authRejected(
                status: MirageSyncProtocol.AuthStatus.versionMismatch.rawValue,
                message: ""
            )
        }
        guard let clientEphB64 = MirageSyncProtocol.nonNullString(clientHello["ephemeralPub"]),
              let clientEphData = Data(base64Encoded: clientEphB64),
              let clientNonceB64 = MirageSyncProtocol.nonNullString(clientHello["clientNonce"]),
              let clientNonce = Data(base64Encoded: clientNonceB64),
              clientNonce.count == nonceBytes else {
            throw MirageSyncError.protocolError("Invalid CLIENT_HELLO fields")
        }

        let clientEph = try MirageSyncCrypto.decodeEphemeralPublicKey(clientEphData)
        let serverEph = MirageSyncCrypto.generateEphemeralKey()
        let serverNonce = MirageSyncCrypto.randomBytes(nonceBytes)
        let serverHelloDict: [String: Any] = [
            "version": MirageSyncProtocol.version,
            "ephemeralPub": serverEph.publicKey.x963Representation.base64EncodedString(),
            "serverNonce": serverNonce.base64EncodedString(),
        ]
        let rawServerHello = try JSONSerialization.data(withJSONObject: serverHelloDict)
        try transport.writePlainFrame(type: .serverHello, payload: rawServerHello)

        let sharedSecret = try MirageSyncCrypto.ecdh(localPrivate: serverEph, remotePublic: clientEph)
        let keys = MirageSyncCrypto.deriveSessionKeys(
            sharedSecret: sharedSecret,
            clientNonce: clientNonce,
            serverNonce: serverNonce,
            rawClientHello: clientHelloFrame.payload,
            rawServerHello: rawServerHello
        )
        try transport.enableEncryption(sendKey: keys.s2cKey, recvKey: keys.c2sKey)

        let clientAuthFrame = try transport.readFrameExpecting(.clientAuth)
        let clientAuth = try clientAuthFrame.jsonDictionary()

        let clientPeer: MirageSyncPeerInfo
        do {
            let clientID = MirageSyncProtocol.nonNullString(clientAuth["deviceId"]) ?? ""
            clientPeer = try parseAndVerifyPeer(
                authDict: clientAuth,
                signedMessage: MirageSyncCrypto.clientIdentityMessage(
                    authBinding: keys.authBinding,
                    deviceID: clientID
                )
            )
        } catch {
            try rejectAuth(transport: transport, status: .failed, wireMessage: "Invalid peer identity signature")
        }

        let rawMode = MirageSyncProtocol.nonNullString(clientAuth["authMode"]) ?? ""
        guard let authMode = MirageSyncProtocol.AuthMode(rawValue: rawMode) else {
            try rejectAuth(transport: transport, status: .failed, wireMessage: "Unsupported authMode")
        }

        var derivedPairingKey: Data?
        switch authMode {
        case .trusted:
            if gate.isIPLockedOut(remoteIP) {
                try rejectAuth(transport: transport, status: .lockedOut, wireMessage: "Source temporarily locked")
            }
            guard let known = trustStore.find(deviceID: clientPeer.deviceID) else {
                try rejectAuth(transport: transport, status: .pinRequired, wireMessage: "Pairing required")
            }
            guard MirageSyncCrypto.constantTimeEquals(known.fingerprintHex, clientPeer.fingerprintHex) else {
                let failStatus = gate.recordTrustedAuthFailure(
                    remoteIP: remoteIP,
                    submittedID: clientPeer.deviceID
                )
                let status: MirageSyncProtocol.AuthStatus = failStatus == .lockedOut ? .lockedOut : .failed
                try rejectAuth(transport: transport, status: status, wireMessage: "Untrusted peer identity key")
            }
            gate.clearThrottle(remoteIP: remoteIP, submittedID: clientPeer.deviceID)

        case .pin, .qr:
            guard let proofB64 = MirageSyncProtocol.nonNullString(clientAuth["pairingProof"]),
                  let submittedProof = Data(base64Encoded: proofB64) else {
                try rejectAuth(transport: transport, status: .failed, wireMessage: "Malformed pairing proof")
            }
            var capturedKey: Data?
            let verifyStatus = gate.verifyAndConsume(
                remoteIP: remoteIP,
                submittedID: clientPeer.deviceID,
                mode: authMode
            ) { secret in
                let candidateKey = try MirageSyncCrypto.derivePairingKey(
                    secret: secret,
                    authBinding: keys.authBinding
                )
                let expected = MirageSyncCrypto.computeClientPairingProof(
                    pairingKey: candidateKey,
                    authBinding: keys.authBinding,
                    clientFingerprintHex: clientPeer.fingerprintHex
                )
                guard MirageSyncCrypto.constantTimeEquals(expected, submittedProof) else {
                    return false
                }
                capturedKey = candidateKey
                return true
            }
            guard verifyStatus == .ok, let matchedKey = capturedKey else {
                let status: MirageSyncProtocol.AuthStatus
                switch verifyStatus {
                case .pinRequired: status = .pinRequired
                case .lockedOut: status = .lockedOut
                case .ok, .failed: status = .failed
                }
                try rejectAuth(
                    transport: transport,
                    status: status,
                    wireMessage: "Pairing rejected: \(status.rawValue)"
                )
            }
            derivedPairingKey = matchedKey
        }

        let candidateHost = (remoteIP == "unknown" || remoteIP.isEmpty) ? "" : remoteIP
        try saveTrustedPeer(
            clientPeer,
            into: trustStore,
            host: candidateHost,
            port: 0,
            defaultPortIfUnknown: MirageSyncProtocol.defaultPort
        )

        let localPubX963 = local.publicKeyX963
        let localFingerprint = MirageSyncCrypto.fingerprintHex(localPubX963)
        let serverSignature = try MirageSyncCrypto.signDER(
            privateKey: local.signingKey,
            message: MirageSyncCrypto.serverIdentityMessage(
                authBinding: keys.authBinding,
                deviceID: local.deviceID
            )
        )
        var serverAuth: [String: Any] = [
            "status": MirageSyncProtocol.AuthStatus.ok.rawValue,
            "deviceId": local.deviceID,
            "deviceName": local.deviceName,
            "platform": local.platform,
            "appVersion": local.appVersion,
            "capabilities": local.capabilityWireStrings,
            "identityPub": localPubX963.base64EncodedString(),
            "identitySig": serverSignature.base64EncodedString(),
        ]
        if let derivedPairingKey {
            let serverProof = MirageSyncCrypto.computeServerPairingProof(
                pairingKey: derivedPairingKey,
                authBinding: keys.authBinding,
                serverFingerprintHex: localFingerprint
            )
            serverAuth["pairingProof"] = serverProof.base64EncodedString()
        }
        try transport.writeJSON(type: .serverAuth, object: serverAuth)
        try transport.setReadTimeout(seconds: 0)
        return MirageSyncSession(
            socket: socket,
            transport: transport,
            localIdentity: local,
            remotePeer: clientPeer,
            safetyCode: keys.safetyCode,
            initiatedByLocal: false
        )
    }

    // MARK: - Helpers

    private static func saveTrustedPeer(
        _ peer: MirageSyncPeerInfo,
        into trustStore: MirageSyncTrustStoreProtocol,
        host: String = "",
        port: UInt16 = 0,
        defaultPortIfUnknown: UInt16 = 0
    ) throws {
        let existing = trustStore.find(deviceID: peer.deviceID)
        let trimmedHost = host.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedHost: String
        if !trimmedHost.isEmpty {
            if trimmedHost == "127.0.0.1",
               let prev = existing?.lastHost,
               !prev.isEmpty,
               prev != "127.0.0.1" {
                resolvedHost = prev
            } else {
                resolvedHost = trimmedHost
            }
        } else {
            resolvedHost = existing?.lastHost ?? ""
        }

        let resolvedPort: UInt16
        if port > 0 {
            resolvedPort = port
        } else if let prevPort = existing?.lastPort, prevPort > 0 {
            resolvedPort = prevPort
        } else if !resolvedHost.isEmpty, defaultPortIfUnknown > 0 {
            resolvedPort = defaultPortIfUnknown
        } else {
            resolvedPort = 0
        }

        let resolvedCaps = peer.capabilities.isEmpty ? (existing?.capabilities ?? []) : peer.capabilities
        let pairedAt = existing?.pairedAtMs ?? Int64(Date().timeIntervalSince1970 * 1000)
        try trustStore.save(MirageSyncTrustedPeer(
            deviceID: peer.deviceID,
            deviceName: peer.deviceName,
            platform: peer.platform,
            fingerprintHex: peer.fingerprintHex,
            pairedAtMs: pairedAt,
            lastHost: resolvedHost,
            lastPort: resolvedPort,
            capabilities: resolvedCaps
        ))
    }

    private static func rejectAuth(
        transport: MirageSyncTransport,
        status: MirageSyncProtocol.AuthStatus,
        wireMessage: String
    ) throws -> Never {
        try? transport.writeJSON(type: .serverAuth, object: [
            "status": status.rawValue,
            "message": wireMessage,
        ])
        throw MirageSyncError.authRejected(status: status.rawValue, message: "")
    }

    private static func parseAndVerifyPeer(
        authDict: [String: Any],
        signedMessage: Data
    ) throws -> MirageSyncPeerInfo {
        guard let deviceID = MirageSyncProtocol.nonNullString(authDict["deviceId"]),
              MirageSyncProtocol.isValidDeviceID(deviceID),
              let pubB64 = MirageSyncProtocol.nonNullString(authDict["identityPub"]),
              let pubX963 = Data(base64Encoded: pubB64),
              let sigB64 = MirageSyncProtocol.nonNullString(authDict["identitySig"]),
              let signature = Data(base64Encoded: sigB64) else {
            throw MirageSyncError.protocolError("Missing peer identity fields")
        }
        let pubKey = try MirageSyncCrypto.decodeIdentityPublicKey(pubX963)
        guard MirageSyncCrypto.verifyDER(publicKey: pubKey, message: signedMessage, derSignature: signature) else {
            throw MirageSyncError.authRejected(
                status: MirageSyncProtocol.AuthStatus.failed.rawValue,
                message: ""
            )
        }
        let rawCaps = (authDict["capabilities"] as? [Any] ?? [])
            .compactMap { $0 as? String }
            .filter { !$0.isEmpty && $0.count <= 64 }
        var seen = Set<String>()
        let uniqueCaps = rawCaps.filter { seen.insert($0).inserted }
        return MirageSyncPeerInfo(
            deviceID: deviceID,
            deviceName: MirageSyncProtocol.nonNullString(authDict["deviceName"]) ?? "Mirage",
            platform: MirageSyncProtocol.nonNullString(authDict["platform"]) ?? "",
            appVersion: MirageSyncProtocol.nonNullString(authDict["appVersion"]) ?? "",
            capabilities: uniqueCaps,
            fingerprintHex: MirageSyncCrypto.fingerprintHex(pubX963)
        )
    }
}
