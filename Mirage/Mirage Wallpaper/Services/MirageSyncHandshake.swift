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
    let trustGeneration: UInt64

    init(
        socket: Int32,
        transport: MirageSyncTransport,
        localIdentity: MirageSyncLocalIdentity,
        remotePeer: MirageSyncPeerInfo,
        safetyCode: String,
        initiatedByLocal: Bool,
        trustGeneration: UInt64 = 0
    ) {
        self.socket = socket
        self.transport = transport
        self.localIdentity = localIdentity
        self.remotePeer = remotePeer
        self.safetyCode = safetyCode
        self.initiatedByLocal = initiatedByLocal
        self.trustGeneration = trustGeneration
    }

    deinit {
        transport.close()
    }

    var isClosed: Bool {
        transport.isClosed
    }

    func cancel() {
        transport.interrupt()
    }

    func close() {
        transport.close()
    }
}

enum MirageSyncHandshake {
    private static let nonceBytes = 32

    // MARK: - Client Handshake

    static func handshakeAsClient(
        socket: Int32,
        transport existingTransport: MirageSyncTransport? = nil,
        local: MirageSyncLocalIdentity,
        auth: MirageSyncClientAuthConfig,
        trustStore: MirageSyncTrustStoreProtocol,
        remoteHost: String = "",
        remotePort: UInt16 = 0,
        timeoutSeconds: TimeInterval = 15,
        isCancelled: () -> Bool = { false }
    ) throws -> MirageSyncSession {
        let transport = existingTransport ?? MirageSyncTransport(socket: socket)
        do {
            let deadline = ProcessInfo.processInfo.systemUptime + timeoutSeconds

            if auth.mode == .qr {
                guard let token = auth.secret, (16...128).contains(token.count) else {
                    throw MirageSyncError.authRejected(
                        status: MirageSyncProtocol.AuthStatus.failed.rawValue,
                        message: L("缺少配对密钥")
                    )
                }
                guard let expectedFP = auth.expectedServerFingerprint,
                      MirageSyncProtocol.isLowercaseHexSHA256(expectedFP) else {
                    throw MirageSyncError.authRejected(
                        status: MirageSyncProtocol.AuthStatus.failed.rawValue,
                        message: L("对端设备公钥指纹不匹配")
                    )
                }
            } else if auth.mode == .pin {
                guard let secret = auth.secret, !secret.isEmpty else {
                    throw MirageSyncError.authRejected(
                        status: MirageSyncProtocol.AuthStatus.failed.rawValue,
                        message: L("缺少配对密钥")
                    )
                }
            }

            try transport.exchangeMagic(deadline: deadline, isCancelled: isCancelled)

            let keys: MirageSyncCrypto.SessionKeys
            let qrPairingKey: Data?

            if auth.mode == .pin {
                guard let secret = auth.secret, !secret.isEmpty else {
                    throw MirageSyncError.authRejected(
                        status: MirageSyncProtocol.AuthStatus.failed.rawValue,
                        message: L("缺少配对密钥")
                    )
                }
                let w = try MirageSyncSPAKE2.derivePasswordScalar(pin: secret)
                let x = MirageSyncSPAKE2.randomNonZeroScalar()
                let pA = MirageSyncSPAKE2.makeClientShare(x: x, w: w)
                let clientNonce = MirageSyncCrypto.randomBytes(nonceBytes)
                let clientHelloDict: [String: Any] = [
                    "version": MirageSyncProtocol.version,
                    "kex": MirageSyncProtocol.KeyExchangeMode.spake2P256.rawValue,
                    "pakePub": pA.base64EncodedString(),
                    "clientNonce": clientNonce.base64EncodedString(),
                ]
                let rawClientHello = try JSONSerialization.data(withJSONObject: clientHelloDict)
                try transport.writePlainFrame(
                    type: .clientHello,
                    payload: rawClientHello,
                    deadline: deadline,
                    isCancelled: isCancelled
                )

                let serverHelloFrame = try transport.readPlainFrame(
                    maximum: MirageSyncProtocol.maxHandshakeFrame,
                    deadline: deadline,
                    isCancelled: isCancelled
                )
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
                if let helloStatus = MirageSyncProtocol.nonNullString(serverHello["status"]),
                   helloStatus != MirageSyncProtocol.AuthStatus.ok.rawValue {
                    throw MirageSyncError.authRejected(status: helloStatus, message: "")
                }
                guard MirageSyncProtocol.nonNullString(serverHello["kex"])
                        == MirageSyncProtocol.KeyExchangeMode.spake2P256.rawValue else {
                    throw MirageSyncError.authRejected(
                        status: MirageSyncProtocol.AuthStatus.versionMismatch.rawValue,
                        message: ""
                    )
                }
                guard let serverPakeB64 = MirageSyncProtocol.nonNullString(serverHello["pakePub"]),
                      let pB = Data(base64Encoded: serverPakeB64),
                      let serverNonceB64 = MirageSyncProtocol.nonNullString(serverHello["serverNonce"]),
                      let serverNonce = Data(base64Encoded: serverNonceB64),
                      serverNonce.count == nonceBytes else {
                    throw MirageSyncError.protocolError("Invalid SPAKE2 SERVER_HELLO fields")
                }

                let sharedK = try MirageSyncSPAKE2.computeClientSharedPoint(x: x, w: w, peerShareB: pB)
                let aad = MirageSyncCrypto.sha256(
                    Data("MirageSync-v1-hello".utf8),
                    rawClientHello,
                    serverHelloFrame.payload
                )
                let spakeKeys = MirageSyncSPAKE2.deriveTranscriptAndKeys(
                    pA: pA,
                    pB: pB,
                    sharedK: sharedK,
                    wBytes: w.bigEndianData,
                    aad: aad
                )
                try transport.writePlainFrame(
                    type: .clientPakeConfirm,
                    payload: try JSONSerialization.data(withJSONObject: [
                        "confirm": spakeKeys.cA.base64EncodedString(),
                    ]),
                    deadline: deadline,
                    isCancelled: isCancelled
                )

                let serverPakeFrame = try transport.readPlainFrame(
                    maximum: MirageSyncProtocol.maxHandshakeFrame,
                    deadline: deadline,
                    isCancelled: isCancelled
                )
                guard serverPakeFrame.type == .serverPakeConfirm else {
                    throw MirageSyncError.protocolError("Expected SERVER_PAKE_CONFIRM frame")
                }
                let serverPake = try serverPakeFrame.jsonDictionary()
                let pakeStatus = MirageSyncProtocol.nonNullString(serverPake["status"]) ?? ""
                guard pakeStatus == MirageSyncProtocol.AuthStatus.ok.rawValue else {
                    throw MirageSyncError.authRejected(status: pakeStatus, message: "")
                }
                guard let confirmB64 = MirageSyncProtocol.nonNullString(serverPake["confirm"]),
                      let serverConfirm = Data(base64Encoded: confirmB64),
                      MirageSyncCrypto.constantTimeEquals(serverConfirm, spakeKeys.cB) else {
                    throw MirageSyncError.authRejected(
                        status: MirageSyncProtocol.AuthStatus.failed.rawValue,
                        message: ""
                    )
                }

                keys = MirageSyncCrypto.deriveSessionKeys(
                    sharedSecret: spakeKeys.ke,
                    clientNonce: clientNonce,
                    serverNonce: serverNonce,
                    rawClientHello: rawClientHello,
                    rawServerHello: serverHelloFrame.payload,
                    extraTranscript: spakeKeys.cA + spakeKeys.cB
                )
                qrPairingKey = nil
            } else {
                let clientEph = MirageSyncCrypto.generateEphemeralKey()
                let clientNonce = MirageSyncCrypto.randomBytes(nonceBytes)
                let clientHelloDict: [String: Any] = [
                    "version": MirageSyncProtocol.version,
                    "kex": MirageSyncProtocol.KeyExchangeMode.ecdhP256.rawValue,
                    "ephemeralPub": clientEph.publicKey.x963Representation.base64EncodedString(),
                    "clientNonce": clientNonce.base64EncodedString(),
                ]
                let rawClientHello = try JSONSerialization.data(withJSONObject: clientHelloDict)
                try transport.writePlainFrame(
                    type: .clientHello,
                    payload: rawClientHello,
                    deadline: deadline,
                    isCancelled: isCancelled
                )

                let serverHelloFrame = try transport.readPlainFrame(
                    maximum: MirageSyncProtocol.maxHandshakeFrame,
                    deadline: deadline,
                    isCancelled: isCancelled
                )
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
                if let serverKex = MirageSyncProtocol.nonNullString(serverHello["kex"]),
                   serverKex != MirageSyncProtocol.KeyExchangeMode.ecdhP256.rawValue {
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
                keys = MirageSyncCrypto.deriveSessionKeys(
                    sharedSecret: sharedSecret,
                    clientNonce: clientNonce,
                    serverNonce: serverNonce,
                    rawClientHello: rawClientHello,
                    rawServerHello: serverHelloFrame.payload
                )
                if auth.mode == .qr {
                    guard let secret = auth.secret, !secret.isEmpty else {
                        throw MirageSyncError.authRejected(
                            status: MirageSyncProtocol.AuthStatus.failed.rawValue,
                            message: L("缺少配对密钥")
                        )
                    }
                    qrPairingKey = try MirageSyncCrypto.derivePairingKey(
                        secret: secret,
                        authBinding: keys.authBinding
                    )
                } else {
                    qrPairingKey = nil
                }
            }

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
                "maxOfferFrame": MirageSyncProtocol.maxOfferFrame,
            ]
            if auth.mode == .qr, let qrPairingKey {
                let proof = MirageSyncCrypto.computeClientPairingProof(
                    pairingKey: qrPairingKey,
                    authBinding: keys.authBinding,
                    clientFingerprintHex: localFingerprint
                )
                clientAuth["pairingProof"] = proof.base64EncodedString()
            }
            try transport.writeJSON(
                type: .clientAuth,
                object: clientAuth,
                deadline: deadline,
                isCancelled: isCancelled
            )

            let serverAuthFrame = try transport.readFrameExpecting(
                .serverAuth,
                deadline: deadline,
                isCancelled: isCancelled
            )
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

            let sessionTrustGeneration: UInt64
            switch auth.mode {
            case .trusted:
                guard let (trusted, trustedGeneration) = trustStore.findWithGeneration(deviceID: serverPeer.deviceID) else {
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
                let updated = try updateTrustedPeerMetadata(
                    serverPeer,
                    existing: trusted,
                    expectedGeneration: trustedGeneration,
                    into: trustStore,
                    host: remoteHost,
                    port: remotePort
                )
                guard updated else {
                    throw MirageSyncError.authRejected(
                        status: MirageSyncProtocol.AuthStatus.pinRequired.rawValue,
                        message: L("该设备已从信任列表中移除。")
                    )
                }
                sessionTrustGeneration = trustedGeneration

            case .pin:
                sessionTrustGeneration = try saveNewlyPairedPeer(
                    serverPeer,
                    into: trustStore,
                    host: remoteHost,
                    port: remotePort
                )

            case .qr:
                guard let qrPairingKey,
                      let proofStr = MirageSyncProtocol.nonNullString(serverAuth["pairingProof"]),
                      !proofStr.isEmpty,
                      let serverProof = Data(base64Encoded: proofStr) else {
                    throw MirageSyncError.authRejected(
                        status: MirageSyncProtocol.AuthStatus.failed.rawValue,
                        message: ""
                    )
                }
                let expectedProof = MirageSyncCrypto.computeServerPairingProof(
                    pairingKey: qrPairingKey,
                    authBinding: keys.authBinding,
                    serverFingerprintHex: serverPeer.fingerprintHex
                )
                guard MirageSyncCrypto.constantTimeEquals(serverProof, expectedProof) else {
                    throw MirageSyncError.authRejected(
                        status: MirageSyncProtocol.AuthStatus.failed.rawValue,
                        message: ""
                    )
                }
                sessionTrustGeneration = try saveNewlyPairedPeer(
                    serverPeer,
                    into: trustStore,
                    host: remoteHost,
                    port: remotePort
                )
            }

            return MirageSyncSession(
                socket: socket,
                transport: transport,
                localIdentity: local,
                remotePeer: serverPeer,
                safetyCode: keys.safetyCode,
                initiatedByLocal: true,
                trustGeneration: sessionTrustGeneration
            )
        } catch {
            transport.close()
            throw error
        }
    }

    // MARK: - Server Handshake

    static func handshakeAsServer(
        socket: Int32,
        transport existingTransport: MirageSyncTransport? = nil,
        remoteIP: String,
        local: MirageSyncLocalIdentity,
        trustStore: MirageSyncTrustStoreProtocol,
        gate: MirageSyncPairingGate,
        timeoutSeconds: TimeInterval = 15,
        isCancelled: () -> Bool = { false }
    ) throws -> MirageSyncSession {
        let transport = existingTransport ?? MirageSyncTransport(socket: socket)
        do {
            if gate.isIPLockedOut(remoteIP) {
                throw MirageSyncError.authRejected(
                    status: MirageSyncProtocol.AuthStatus.lockedOut.rawValue,
                    message: ""
                )
            }
            let deadline = ProcessInfo.processInfo.systemUptime + timeoutSeconds
            try transport.exchangeMagic(deadline: deadline, isCancelled: isCancelled)

            let clientHelloFrame = try transport.readPlainFrame(
                maximum: MirageSyncProtocol.maxHandshakeFrame,
                deadline: deadline,
                isCancelled: isCancelled
            )
            guard clientHelloFrame.type == .clientHello else {
                throw MirageSyncError.protocolError("Expected CLIENT_HELLO frame")
            }
            let clientHello = try clientHelloFrame.jsonDictionary()
            guard MirageSyncProtocol.int64Value(clientHello["version"]) == Int64(MirageSyncProtocol.version) else {
                try rejectPlainServerHello(
                    transport: transport,
                    status: .versionMismatch,
                    deadline: deadline,
                    isCancelled: isCancelled
                )
            }

            let rawKex = MirageSyncProtocol.nonNullString(clientHello["kex"])
                ?? MirageSyncProtocol.KeyExchangeMode.ecdhP256.rawValue
            guard let kexMode = MirageSyncProtocol.KeyExchangeMode(rawValue: rawKex) else {
                throw MirageSyncError.protocolError("Unsupported key exchange mode: \(rawKex)")
            }

            let keys: MirageSyncCrypto.SessionKeys
            switch kexMode {
            case .spake2P256:
                keys = try performServerSPAKE2(
                    transport: transport,
                    clientHelloFrame: clientHelloFrame,
                    clientHello: clientHello,
                    remoteIP: remoteIP,
                    gate: gate,
                    deadline: deadline,
                    isCancelled: isCancelled
                )

            case .ecdhP256:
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
                    "kex": MirageSyncProtocol.KeyExchangeMode.ecdhP256.rawValue,
                    "ephemeralPub": serverEph.publicKey.x963Representation.base64EncodedString(),
                    "serverNonce": serverNonce.base64EncodedString(),
                ]
                let rawServerHello = try JSONSerialization.data(withJSONObject: serverHelloDict)
                try transport.writePlainFrame(
                    type: .serverHello,
                    payload: rawServerHello,
                    deadline: deadline,
                    isCancelled: isCancelled
                )

                let sharedSecret = try MirageSyncCrypto.ecdh(localPrivate: serverEph, remotePublic: clientEph)
                keys = MirageSyncCrypto.deriveSessionKeys(
                    sharedSecret: sharedSecret,
                    clientNonce: clientNonce,
                    serverNonce: serverNonce,
                    rawClientHello: clientHelloFrame.payload,
                    rawServerHello: rawServerHello
                )
            }

            try transport.enableEncryption(sendKey: keys.s2cKey, recvKey: keys.c2sKey)

            let clientAuthFrame = try transport.readFrameExpecting(
                .clientAuth,
                deadline: deadline,
                isCancelled: isCancelled
            )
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
                try rejectAuth(
                    transport: transport,
                    status: .failed,
                    wireMessage: "Invalid peer identity signature",
                    deadline: deadline,
                    isCancelled: isCancelled
                )
            }

            let rawMode = MirageSyncProtocol.nonNullString(clientAuth["authMode"]) ?? ""
            guard let authMode = MirageSyncProtocol.AuthMode(rawValue: rawMode) else {
                try rejectAuth(
                    transport: transport,
                    status: .failed,
                    wireMessage: "Unsupported authMode",
                    deadline: deadline,
                    isCancelled: isCancelled
                )
            }

            var derivedQRPairingKey: Data?
            let trustedEntryForUpdate: (peer: MirageSyncTrustedPeer, generation: UInt64)?
            switch kexMode {
            case .spake2P256:
                guard authMode == .pin else {
                    try rejectAuth(
                        transport: transport,
                        status: .failed,
                        wireMessage: "SPAKE2 only permits PIN pairing",
                        deadline: deadline,
                        isCancelled: isCancelled
                    )
                }
                trustedEntryForUpdate = nil

            case .ecdhP256:
                switch authMode {
                case .pin:
                    try rejectAuth(
                        transport: transport,
                        status: .versionMismatch,
                        wireMessage: "PIN pairing requires SPAKE2",
                        deadline: deadline,
                        isCancelled: isCancelled
                    )

                case .trusted:
                    if gate.isIPLockedOut(remoteIP) {
                        try rejectAuth(
                            transport: transport,
                            status: .lockedOut,
                            wireMessage: "Source temporarily locked",
                            deadline: deadline,
                            isCancelled: isCancelled
                        )
                    }
                    guard let knownEntry = trustStore.findWithGeneration(deviceID: clientPeer.deviceID) else {
                        try rejectAuth(
                            transport: transport,
                            status: .pinRequired,
                            wireMessage: "Pairing required",
                            deadline: deadline,
                            isCancelled: isCancelled
                        )
                    }
                    let known = knownEntry.peer
                    guard MirageSyncCrypto.constantTimeEquals(known.fingerprintHex, clientPeer.fingerprintHex) else {
                        let failStatus = gate.recordTrustedAuthFailure(
                            remoteIP: remoteIP,
                            submittedID: clientPeer.deviceID
                        )
                        let status: MirageSyncProtocol.AuthStatus = failStatus == .lockedOut ? .lockedOut : .failed
                        try rejectAuth(
                            transport: transport,
                            status: status,
                            wireMessage: "Untrusted peer identity key",
                            deadline: deadline,
                            isCancelled: isCancelled
                        )
                    }
                    gate.clearThrottle(remoteIP: remoteIP, submittedID: clientPeer.deviceID)
                    trustedEntryForUpdate = knownEntry

                case .qr:
                    guard let proofB64 = MirageSyncProtocol.nonNullString(clientAuth["pairingProof"]),
                          let submittedProof = Data(base64Encoded: proofB64) else {
                        try rejectAuth(
                            transport: transport,
                            status: .failed,
                            wireMessage: "Malformed pairing proof",
                            deadline: deadline,
                            isCancelled: isCancelled
                        )
                    }
                    var capturedKey: Data?
                    let verifyStatus = gate.verifyAndConsume(
                        remoteIP: remoteIP,
                        submittedID: clientPeer.deviceID,
                        mode: .qr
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
                            wireMessage: "Pairing rejected: \(status.rawValue)",
                            deadline: deadline,
                            isCancelled: isCancelled
                        )
                    }
                    derivedQRPairingKey = matchedKey
                    trustedEntryForUpdate = nil
                }
            }

            let candidateHost = (remoteIP == "unknown" || remoteIP.isEmpty) ? "" : remoteIP
            let sessionTrustGeneration: UInt64
            if let trustedEntry = trustedEntryForUpdate {
                let updated = try updateTrustedPeerMetadata(
                    clientPeer,
                    existing: trustedEntry.peer,
                    expectedGeneration: trustedEntry.generation,
                    into: trustStore,
                    host: candidateHost,
                    port: 0,
                    defaultPortIfUnknown: MirageSyncProtocol.defaultPort
                )
                guard updated else {
                    try rejectAuth(
                        transport: transport,
                        status: .pinRequired,
                        wireMessage: "Trust revoked",
                        deadline: deadline,
                        isCancelled: isCancelled
                    )
                }
                sessionTrustGeneration = trustedEntry.generation
            } else {
                sessionTrustGeneration = try saveNewlyPairedPeer(
                    clientPeer,
                    into: trustStore,
                    host: candidateHost,
                    port: 0,
                    defaultPortIfUnknown: MirageSyncProtocol.defaultPort
                )
            }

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
                "maxOfferFrame": MirageSyncProtocol.maxOfferFrame,
            ]
            if let derivedQRPairingKey {
                let serverProof = MirageSyncCrypto.computeServerPairingProof(
                    pairingKey: derivedQRPairingKey,
                    authBinding: keys.authBinding,
                    serverFingerprintHex: localFingerprint
                )
                serverAuth["pairingProof"] = serverProof.base64EncodedString()
            }
            try transport.writeJSON(
                type: .serverAuth,
                object: serverAuth,
                deadline: deadline,
                isCancelled: isCancelled
            )
            return MirageSyncSession(
                socket: socket,
                transport: transport,
                localIdentity: local,
                remotePeer: clientPeer,
                safetyCode: keys.safetyCode,
                initiatedByLocal: false,
                trustGeneration: sessionTrustGeneration
            )
        } catch {
            transport.close()
            throw error
        }
    }

    // MARK: - Helpers

    private static func performServerSPAKE2(
        transport: MirageSyncTransport,
        clientHelloFrame: MirageSyncTransport.Frame,
        clientHello: [String: Any],
        remoteIP: String,
        gate: MirageSyncPairingGate,
        deadline: TimeInterval,
        isCancelled: () -> Bool
    ) throws -> MirageSyncCrypto.SessionKeys {
        guard let clientPakeB64 = MirageSyncProtocol.nonNullString(clientHello["pakePub"]),
              let pA = Data(base64Encoded: clientPakeB64),
              let clientNonceB64 = MirageSyncProtocol.nonNullString(clientHello["clientNonce"]),
              let clientNonce = Data(base64Encoded: clientNonceB64),
              clientNonce.count == nonceBytes else {
            throw MirageSyncError.protocolError("Invalid SPAKE2 CLIENT_HELLO fields")
        }

        let beginResult = gate.beginSPAKE2PIN(remoteIP: remoteIP)
        let activePIN: String
        let generation: UInt64
        let attemptID: UInt64
        switch beginResult {
        case .ready(let pin, let gen, let id):
            activePIN = pin
            generation = gen
            attemptID = id
        case .pinRequired:
            try rejectPlainServerHello(
                transport: transport,
                status: .pinRequired,
                deadline: deadline,
                isCancelled: isCancelled
            )
        case .lockedOut:
            try rejectPlainServerHello(
                transport: transport,
                status: .lockedOut,
                deadline: deadline,
                isCancelled: isCancelled
            )
        }

        var attemptCompleted = false
        defer {
            if !attemptCompleted {
                gate.abandonSPAKE2Attempt(attemptID: attemptID)
            }
        }

        let w = try MirageSyncSPAKE2.derivePasswordScalar(pin: activePIN)
        let y = MirageSyncSPAKE2.randomNonZeroScalar()
        let pB = MirageSyncSPAKE2.makeServerShare(y: y, w: w)
        let serverNonce = MirageSyncCrypto.randomBytes(nonceBytes)
        let fallbackRandomK = MirageSyncCrypto.randomBytes(65)
        let serverK = try MirageSyncSPAKE2.computeServerSharedPointConstantTime(
            y: y,
            w: w,
            peerShareA: pA,
            fallbackRandomK: fallbackRandomK
        )

        let serverHelloDict: [String: Any] = [
            "version": MirageSyncProtocol.version,
            "status": MirageSyncProtocol.AuthStatus.ok.rawValue,
            "kex": MirageSyncProtocol.KeyExchangeMode.spake2P256.rawValue,
            "pakePub": pB.base64EncodedString(),
            "serverNonce": serverNonce.base64EncodedString(),
        ]
        let rawServerHello = try JSONSerialization.data(withJSONObject: serverHelloDict)
        try transport.writePlainFrame(
            type: .serverHello,
            payload: rawServerHello,
            deadline: deadline,
            isCancelled: isCancelled
        )

        let aad = MirageSyncCrypto.sha256(
            Data("MirageSync-v1-hello".utf8),
            clientHelloFrame.payload,
            rawServerHello
        )
        let spakeKeys = MirageSyncSPAKE2.deriveTranscriptAndKeys(
            pA: pA,
            pB: pB,
            sharedK: serverK.sharedK,
            wBytes: w.bigEndianData,
            aad: aad
        )

        let confirmFrame = try transport.readPlainFrame(
            maximum: MirageSyncProtocol.maxHandshakeFrame,
            deadline: deadline,
            isCancelled: isCancelled
        )
        let submittedConfirm: Data?
        if confirmFrame.type == .clientPakeConfirm,
           let confirmDict = try? confirmFrame.jsonDictionary(),
           let confirmB64 = MirageSyncProtocol.nonNullString(confirmDict["confirm"]) {
            submittedConfirm = Data(base64Encoded: confirmB64)
        } else {
            submittedConfirm = nil
        }

        attemptCompleted = true
        let verifyStatus = gate.completeSPAKE2PIN(
            attemptID: attemptID,
            remoteIP: remoteIP,
            submittedID: "spake2:\(remoteIP)",
            expectedGeneration: generation
        ) {
            let matches = submittedConfirm.map {
                MirageSyncCrypto.constantTimeEquals($0, spakeKeys.cA)
            } ?? false
            return matches && !serverK.isInvalidShare
        }

        guard verifyStatus == .ok else {
            let status: MirageSyncProtocol.AuthStatus
            switch verifyStatus {
            case .pinRequired: status = .pinRequired
            case .lockedOut: status = .lockedOut
            case .ok, .failed: status = .failed
            }
            if let rejectPayload = try? JSONSerialization.data(withJSONObject: ["status": status.rawValue]) {
                try? transport.writePlainFrame(
                    type: .serverPakeConfirm,
                    payload: rejectPayload,
                    deadline: deadline,
                    isCancelled: isCancelled
                )
            }
            throw MirageSyncError.authRejected(status: status.rawValue, message: "")
        }

        let confirmPayload = try JSONSerialization.data(withJSONObject: [
            "status": MirageSyncProtocol.AuthStatus.ok.rawValue,
            "confirm": spakeKeys.cB.base64EncodedString(),
        ])
        try transport.writePlainFrame(
            type: .serverPakeConfirm,
            payload: confirmPayload,
            deadline: deadline,
            isCancelled: isCancelled
        )

        return MirageSyncCrypto.deriveSessionKeys(
            sharedSecret: spakeKeys.ke,
            clientNonce: clientNonce,
            serverNonce: serverNonce,
            rawClientHello: clientHelloFrame.payload,
            rawServerHello: rawServerHello,
            extraTranscript: spakeKeys.cA + spakeKeys.cB
        )
    }

    private static func rejectPlainServerHello(
        transport: MirageSyncTransport,
        status: MirageSyncProtocol.AuthStatus,
        deadline: TimeInterval,
        isCancelled: () -> Bool
    ) throws -> Never {
        if let payload = try? JSONSerialization.data(withJSONObject: [
            "version": MirageSyncProtocol.version,
            "status": status.rawValue,
        ]) {
            try? transport.writePlainFrame(
                type: .serverHello,
                payload: payload,
                deadline: deadline,
                isCancelled: isCancelled
            )
        }
        throw MirageSyncError.authRejected(status: status.rawValue, message: "")
    }

    @discardableResult
    private static func saveNewlyPairedPeer(
        _ peer: MirageSyncPeerInfo,
        into trustStore: MirageSyncTrustStoreProtocol,
        host: String = "",
        port: UInt16 = 0,
        defaultPortIfUnknown: UInt16 = 0
    ) throws -> UInt64 {
        let existing = trustStore.find(deviceID: peer.deviceID)
        let record = buildMergedTrustedPeer(
            peer,
            existing: existing,
            host: host,
            port: port,
            defaultPortIfUnknown: defaultPortIfUnknown
        )
        return try trustStore.saveTrustedPeer(record)
    }

    private static func updateTrustedPeerMetadata(
        _ peer: MirageSyncPeerInfo,
        existing: MirageSyncTrustedPeer,
        expectedGeneration: UInt64,
        into trustStore: MirageSyncTrustStoreProtocol,
        host: String = "",
        port: UInt16 = 0,
        defaultPortIfUnknown: UInt16 = 0
    ) throws -> Bool {
        let record = buildMergedTrustedPeer(
            peer,
            existing: existing,
            host: host,
            port: port,
            defaultPortIfUnknown: defaultPortIfUnknown
        )
        return try trustStore.updateIfTrusted(
            record,
            expectedFingerprintHex: existing.fingerprintHex,
            expectedGeneration: expectedGeneration
        )
    }

    private static func buildMergedTrustedPeer(
        _ peer: MirageSyncPeerInfo,
        existing: MirageSyncTrustedPeer?,
        host: String,
        port: UInt16,
        defaultPortIfUnknown: UInt16
    ) -> MirageSyncTrustedPeer {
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
        return MirageSyncTrustedPeer(
            deviceID: peer.deviceID,
            deviceName: peer.deviceName,
            platform: peer.platform,
            fingerprintHex: peer.fingerprintHex,
            pairedAtMs: pairedAt,
            lastHost: resolvedHost,
            lastPort: resolvedPort,
            capabilities: resolvedCaps
        )
    }

    private static func rejectAuth(
        transport: MirageSyncTransport,
        status: MirageSyncProtocol.AuthStatus,
        wireMessage: String,
        deadline: TimeInterval,
        isCancelled: () -> Bool
    ) throws -> Never {
        try? transport.writeJSON(
            type: .serverAuth,
            object: [
                "status": status.rawValue,
                "message": wireMessage,
            ],
            deadline: deadline,
            isCancelled: isCancelled
        )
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
        let rawMaxOffer = MirageSyncProtocol.int64Value(authDict["maxOfferFrame"])
            .flatMap(Int.init(exactly:))
        let maxOfferFrame: Int
        if let rawMaxOffer, rawMaxOffer >= 4096 {
            maxOfferFrame = min(rawMaxOffer, MirageSyncProtocol.maxOfferFrame)
        } else {
            maxOfferFrame = MirageSyncProtocol.maxEncryptedFrame
        }
        return MirageSyncPeerInfo(
            deviceID: deviceID,
            deviceName: MirageSyncProtocol.nonNullString(authDict["deviceName"]) ?? "Mirage",
            platform: MirageSyncProtocol.nonNullString(authDict["platform"]) ?? "",
            appVersion: MirageSyncProtocol.nonNullString(authDict["appVersion"]) ?? "",
            capabilities: uniqueCaps,
            fingerprintHex: MirageSyncCrypto.fingerprintHex(pubX963),
            maxOfferFrame: maxOfferFrame
        )
    }
}
