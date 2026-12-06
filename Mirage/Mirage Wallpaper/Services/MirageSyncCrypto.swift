//
//  Mirage Wallpaper
//
//  Copyright © 2026 王孝慈. All rights reserved.
//

import CommonCrypto
import CryptoKit
import Foundation

/// Cryptographic primitives for Mirage Sync Protocol v1 (`MRGSYNC1`), covering P-256 ECDH
/// key exchange, HKDF-SHA256 session derivation, PBKDF2 pairing proofs, and AES-256-GCM framing.
enum MirageSyncCrypto {
    static let maxSequenceNumber: UInt64 = 1 << 62
    private static let pbkdf2Iterations: UInt32 = 100_000

    struct SessionKeys: Sendable {
        let c2sKey: Data
        let s2cKey: Data
        let authBinding: Data
        let safetyCode: String
    }

    // MARK: - Key Exchange & Key Derivation

    static func generateIdentityKey() -> P256.Signing.PrivateKey {
        P256.Signing.PrivateKey()
    }

    static func generateEphemeralKey() -> P256.KeyAgreement.PrivateKey {
        P256.KeyAgreement.PrivateKey()
    }

    static func decodeEphemeralPublicKey(_ x963: Data) throws -> P256.KeyAgreement.PublicKey {
        guard x963.count == 65, x963.first == 0x04 else {
            throw MirageSyncError.protocolError("Invalid X9.63 ephemeral public key")
        }
        return try P256.KeyAgreement.PublicKey(x963Representation: x963)
    }

    static func decodeIdentityPublicKey(_ x963: Data) throws -> P256.Signing.PublicKey {
        guard x963.count == 65, x963.first == 0x04 else {
            throw MirageSyncError.protocolError("Invalid X9.63 identity public key")
        }
        return try P256.Signing.PublicKey(x963Representation: x963)
    }

    static func sha256(_ chunks: Data...) -> Data {
        var hasher = SHA256()
        for chunk in chunks where !chunk.isEmpty {
            hasher.update(data: chunk)
        }
        return Data(hasher.finalize())
    }

    static func fingerprintHex(_ x963Public: Data) -> String {
        hexEncode(sha256(x963Public))
    }

    static func ecdh(
        localPrivate: P256.KeyAgreement.PrivateKey,
        remotePublic: P256.KeyAgreement.PublicKey
    ) throws -> Data {
        let shared = try localPrivate.sharedSecretFromKeyAgreement(with: remotePublic)
        return shared.withUnsafeBytes { Data($0) }
    }

    static func signDER(privateKey: P256.Signing.PrivateKey, message: Data) throws -> Data {
        try privateKey.signature(for: message).derRepresentation
    }

    static func verifyDER(
        publicKey: P256.Signing.PublicKey,
        message: Data,
        derSignature: Data
    ) -> Bool {
        guard let signature = try? P256.Signing.ECDSASignature(derRepresentation: derSignature) else {
            return false
        }
        return publicKey.isValidSignature(signature, for: message)
    }

    static func hkdfSHA256(ikm: Data, salt: Data, info: Data, length: Int) -> Data {
        let effectiveSalt = salt.isEmpty ? Data(repeating: 0, count: 32) : salt
        let key = HKDF<SHA256>.deriveKey(
            inputKeyMaterial: SymmetricKey(data: ikm),
            salt: effectiveSalt,
            info: info,
            outputByteCount: length
        )
        return key.withUnsafeBytes { Data($0) }
    }

    static func deriveSessionKeys(
        sharedSecret: Data,
        clientNonce: Data,
        serverNonce: Data,
        rawClientHello: Data,
        rawServerHello: Data,
        extraTranscript: Data = Data()
    ) -> SessionKeys {
        let salt = sha256(Data("MirageSync-v1-salt".utf8), clientNonce, serverNonce)
        let helloTranscript = sha256(
            Data("MirageSync-v1-hello".utf8),
            rawClientHello,
            rawServerHello,
            extraTranscript
        )
        let c2sKey = hkdfSHA256(
            ikm: sharedSecret,
            salt: salt,
            info: Data("mirage-sync-v1-c2s".utf8) + helloTranscript,
            length: 32
        )
        let s2cKey = hkdfSHA256(
            ikm: sharedSecret,
            salt: salt,
            info: Data("mirage-sync-v1-s2c".utf8) + helloTranscript,
            length: 32
        )
        let authBinding = hkdfSHA256(
            ikm: sharedSecret,
            salt: salt,
            info: Data("mirage-sync-v1-auth".utf8) + helloTranscript,
            length: 32
        )
        let sasDigest = sha256(Data("MirageSync-v1-sas".utf8), authBinding)
        let rawValue = sasDigest.withUnsafeBytes { ptr -> UInt32 in
            UInt32(bigEndian: ptr.loadUnaligned(as: UInt32.self))
        }
        let safetyCode = String(format: "%06u", rawValue % 1_000_000)
        return SessionKeys(
            c2sKey: c2sKey,
            s2cKey: s2cKey,
            authBinding: authBinding,
            safetyCode: safetyCode
        )
    }

    // MARK: - Pairing Proofs

    static func clientIdentityMessage(authBinding: Data, deviceID: String) -> Data {
        Data("MirageSync-v1-client-id".utf8) + authBinding + Data(deviceID.utf8)
    }

    static func serverIdentityMessage(authBinding: Data, deviceID: String) -> Data {
        Data("MirageSync-v1-server-id".utf8) + authBinding + Data(deviceID.utf8)
    }

    static func derivePairingKey(secret: String, authBinding: Data) throws -> Data {
        guard !secret.isEmpty else {
            throw MirageSyncError.authRejected(
                status: MirageSyncProtocol.AuthStatus.failed.rawValue,
                message: L("配对密钥不能为空")
            )
        }
        let utf8 = ContiguousArray(secret.utf8)
        var derived = [UInt8](repeating: 0, count: 32)
        let status: CCCryptorStatus = utf8.withUnsafeBytes { passRaw in
            let passPtr = passRaw.baseAddress?.assumingMemoryBound(to: CChar.self)
            return authBinding.withUnsafeBytes { saltRaw in
                let saltPtr = saltRaw.bindMemory(to: UInt8.self).baseAddress
                return CCKeyDerivationPBKDF(
                    CCPBKDFAlgorithm(kCCPBKDF2),
                    passPtr,
                    utf8.count,
                    saltPtr,
                    authBinding.count,
                    CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256),
                    pbkdf2Iterations,
                    &derived,
                    derived.count
                )
            }
        }
        guard status == kCCSuccess else {
            throw MirageSyncError.protocolError("PBKDF2 key derivation failed: \(status)")
        }
        return Data(derived)
    }

    static func computeClientPairingProof(
        pairingKey: Data,
        authBinding: Data,
        clientFingerprintHex: String
    ) -> Data {
        let message = Data("MirageSync-v1-pair-client".utf8)
            + authBinding
            + Data(clientFingerprintHex.lowercased().utf8)
        return Data(HMAC<SHA256>.authenticationCode(for: message, using: SymmetricKey(data: pairingKey)))
    }

    static func computeServerPairingProof(
        pairingKey: Data,
        authBinding: Data,
        serverFingerprintHex: String
    ) -> Data {
        let message = Data("MirageSync-v1-pair-server".utf8)
            + authBinding
            + Data(serverFingerprintHex.lowercased().utf8)
        return Data(HMAC<SHA256>.authenticationCode(for: message, using: SymmetricKey(data: pairingKey)))
    }

    static func manifestFingerprint(for offer: MirageSyncTransferOffer) -> String {
        var hasher = SHA256()

        func updateLengthPrefixed(_ data: Data) {
            var count = UInt64(data.count).bigEndian
            withUnsafeBytes(of: &count) { hasher.update(data: $0) }
            hasher.update(data: data)
        }

        func updateString(_ value: String) {
            updateLengthPrefixed(Data(value.utf8))
        }

        func updateUInt64(_ value: UInt64) {
            var be = value.bigEndian
            withUnsafeBytes(of: &be) { hasher.update(data: $0) }
        }

        updateString("MirageSync-v1-manifest-fp")
        updateString(offer.sourceKind)
        updateString(offer.wallpaperID)
        updateString(offer.type)
        updateString(offer.title)
        updateString(offer.contentRating)
        updateString(offer.description)
        hasher.update(data: Data([offer.baked ? 1 : 0]))
        updateString(offer.dependencyID)
        updateUInt64(offer.totalBytes)
        updateUInt64(UInt64(offer.files.count))
        for entry in offer.files {
            updateUInt64(UInt64(bitPattern: Int64(entry.index)))
            updateString(entry.path)
            updateUInt64(entry.size)
            updateString(entry.sha256.lowercased())
        }
        return hexEncode(Data(hasher.finalize()))
    }

    // MARK: - Utilities

    static func constantTimeEquals(_ lhs: Data, _ rhs: Data) -> Bool {
        guard lhs.count == rhs.count else { return false }
        var diff: UInt8 = 0
        for (a, b) in zip(lhs, rhs) {
            diff |= a ^ b
        }
        return diff == 0
    }

    static func constantTimeEquals(_ lhs: String, _ rhs: String) -> Bool {
        constantTimeEquals(Data(lhs.utf8), Data(rhs.utf8))
    }

    static func randomBytes(_ count: Int) -> Data {
        guard count > 0 else { return Data() }
        var data = Data(count: count)
        let rc: OSStatus = data.withUnsafeMutableBytes { ptr in
            guard let baseAddress = ptr.baseAddress else { return errSecParam }
            return SecRandomCopyBytes(kSecRandomDefault, count, baseAddress)
        }
        if rc != errSecSuccess {
            var generator = SystemRandomNumberGenerator()
            for index in 0..<count {
                data[index] = UInt8.random(in: 0...255, using: &generator)
            }
        }
        return data
    }

    static func randomPIN6() -> String {
        String(format: "%06d", Int.random(in: 0..<1_000_000))
    }

    static func randomQRToken() -> String {
        randomBytes(18)
            .base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    private static let hexDigits: [UInt8] = Array("0123456789abcdef".utf8)

    static func hexEncode(_ data: Data) -> String {
        var bytes = [UInt8]()
        bytes.reserveCapacity(data.count * 2)
        for byte in data {
            bytes.append(hexDigits[Int(byte >> 4)])
            bytes.append(hexDigits[Int(byte & 0x0F)])
        }
        return String(decoding: bytes, as: UTF8.self)
    }

    // MARK: - Directional Cipher

    /// AES-256-GCM directional cipher with 8-byte header AAD and monotonic sequence nonces.
    final class DirectionalCipher {
        private let sendKey: SymmetricKey
        private let recvKey: SymmetricKey
        private var sendSeq: UInt64 = 0
        private var recvSeq: UInt64 = 0

        init(sendKey: Data, recvKey: Data) throws {
            guard sendKey.count == 32, recvKey.count == 32 else {
                throw MirageSyncError.protocolError("AES-256 key must be 32 bytes")
            }
            self.sendKey = SymmetricKey(data: sendKey)
            self.recvKey = SymmetricKey(data: recvKey)
        }

        func encrypt(headerAAD: Data, plaintext: Data) throws -> Data {
            guard sendSeq < MirageSyncCrypto.maxSequenceNumber else {
                throw MirageSyncError.protocolError("Send sequence limit reached")
            }
            let nonce = try AES.GCM.Nonce(data: buildNonce(sendSeq))
            let sealed = try AES.GCM.seal(plaintext, using: sendKey, nonce: nonce, authenticating: headerAAD)
            sendSeq += 1
            return sealed.ciphertext + sealed.tag
        }

        func decrypt(headerAAD: Data, ciphertextWithTag: Data) throws -> Data {
            guard recvSeq < MirageSyncCrypto.maxSequenceNumber else {
                throw MirageSyncError.protocolError("Receive sequence limit reached")
            }
            guard ciphertextWithTag.count >= MirageSyncProtocol.gcmTagBytes else {
                throw MirageSyncError.protocolError("Ciphertext frame shorter than GCM tag")
            }
            let cipherLength = ciphertextWithTag.count - MirageSyncProtocol.gcmTagBytes
            let ciphertext = ciphertextWithTag.prefix(cipherLength)
            let tag = ciphertextWithTag.suffix(MirageSyncProtocol.gcmTagBytes)
            let nonce = try AES.GCM.Nonce(data: buildNonce(recvSeq))
            let box = try AES.GCM.SealedBox(nonce: nonce, ciphertext: ciphertext, tag: tag)
            let plaintext = try AES.GCM.open(box, using: recvKey, authenticating: headerAAD)
            recvSeq += 1
            return plaintext
        }

        private func buildNonce(_ seq: UInt64) -> Data {
            var nonce = Data(count: 12)
            var bigSeq = seq.bigEndian
            withUnsafeBytes(of: &bigSeq) { ptr in
                nonce.replaceSubrange(4..<12, with: ptr)
            }
            return nonce
        }
    }
}
