//
//  Mirage Wallpaper
//
//  Copyright © 2026 王孝慈. All rights reserved.
//

import CryptoKit
import Darwin
import Foundation

func L(_ key: String, _ arguments: CVarArg...) -> String {
    guard !arguments.isEmpty else { return key }
    return String(format: key, locale: Locale(identifier: "en_US_POSIX"), arguments: arguments)
}

private final class TestReceiveHandler: MirageSyncReceiveDelegate, @unchecked Sendable {
    let workshopDir: URL
    let importedDir: URL
    let stagingDir: URL
    private let lock = NSLock()
    private(set) var abortedTransferIDs: [String] = []
    private(set) var commitCount = 0
    private(set) var lastResumePlans: [MirageSyncResumePlan] = []
    var onOfferReceived: ((MirageSyncTransferOffer) -> Void)?
    var onBeforeCommit: ((MirageSyncTransferOffer) -> Void)?
    var onVerifyLoadable: ((URL, MirageSyncTransferOffer) throws -> Void)?

    init(workshopDir: URL, importedDir: URL, stagingDir: URL) {
        self.workshopDir = workshopDir
        self.importedDir = importedDir
        self.stagingDir = stagingDir
    }

    func syncTransferEngine(
        didReceiveOffer offer: MirageSyncTransferOffer,
        from sender: MirageSyncPeerInfo
    ) -> MirageSyncTransferAccept {
        onOfferReceived?(offer)
        let existing = syncTransferEngine(existingDirectoryFor: offer)
        let offerStage = MirageSyncTransferEngine.stagingDirectory(
            in: stagingDir,
            forTransferID: offer.transferID
        )
        let plans = MirageSyncTransferEngine.planResume(
            offer: offer,
            stagingDir: offerStage,
            existingDir: existing
        )
        lock.withLock {
            lastResumePlans = plans
        }
        return MirageSyncTransferAccept(
            transferID: offer.transferID,
            accepted: true,
            reason: "",
            conflictPolicy: .replace,
            resume: plans
        )
    }

    func syncTransferEngine(existingDirectoryFor offer: MirageSyncTransferOffer) -> URL? {
        guard MirageSyncProtocol.SourceKind(wireValue: offer.sourceKind) == .workshop,
              MirageSyncLibraryIngestor.isValidWorkshopID(offer.wallpaperID) else {
            return nil
        }
        return workshopDir.appending(path: offer.wallpaperID, directoryHint: .isDirectory)
    }

    func syncTransferEngine(
        commitStagedDirectory stagedDir: URL,
        for offer: MirageSyncTransferOffer,
        from sender: MirageSyncPeerInfo
    ) throws -> String {
        try syncTransferEngine(
            commitStagedDirectory: stagedDir,
            for: offer,
            from: sender,
            isAuthorized: { true },
            isCancelled: { false }
        )
    }

    func syncTransferEngine(
        commitStagedDirectory stagedDir: URL,
        for offer: MirageSyncTransferOffer,
        from sender: MirageSyncPeerInfo,
        isAuthorized: () -> Bool,
        isCancelled: () -> Bool
    ) throws -> String {
        onBeforeCommit?(offer)
        lock.withLock {
            commitCount += 1
        }
        let request = MirageSyncIngestRequest(
            workshopID: offer.wallpaperID,
            sourceKind: MirageSyncProtocol.SourceKind(wireValue: offer.sourceKind),
            titleFallback: offer.title,
            conflictPolicy: .replace
        )
        let verifyHook = onVerifyLoadable
        let result = try MirageSyncLibraryIngestor.ingestDirectory(
            managedWorkshopDir: workshopDir,
            importedDir: importedDir,
            stagedDir: stagedDir,
            request: request,
            isAuthorized: isAuthorized,
            isCancelled: isCancelled,
            verifyLoadable: verifyHook.map { hook in
                { url in
                    try hook(url, offer)
                }
            }
        )
        return result.savedID
    }

    func syncTransferEngine(didAbortTransferID transferID: String, error: Error) {
        lock.withLock {
            abortedTransferIDs.append(transferID)
        }
    }
}

private final class LockedBox<T: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: T

    init(_ value: T) {
        self.value = value
    }

    func set(_ next: T) {
        lock.withLock { value = next }
    }

    func get() -> T {
        lock.withLock { value }
    }
}

private typealias LockedFlag = LockedBox<Bool>

private extension LockedBox where T == Bool {
    convenience init() {
        self.init(false)
    }
}

@main
struct MirageSyncRegression {
    static func main() throws {
        try verifyEndpointAndQRParsing()
        try verifySPAKE2VectorsAndSecurity()
        try verifyStrictManifestAndLibraryRules()
        try verifyEndToEndSyncAndTrustRevocation()
        try verifyResumePersistenceAndStagingIntegrity()
        try verifyLarge10000FileManifestRoundTrip()
        try verifyTimeoutsAndActiveCancellation()
        try verifyRound2SecurityAndConcurrency()
        try verifyRound3CanonicalUUIDAndRevocationBoundary()
        try verifyManualPairingReachablePeerRouting()
        print("MirageSyncRegression: ok")
    }

    // MARK: - Helpers

    private static func hexDecode(_ hex: String) -> Data {
        var data = Data()
        data.reserveCapacity(hex.count / 2)
        var idx = hex.startIndex
        while idx < hex.endIndex {
            let next = hex.index(idx, offsetBy: 2)
            data.append(UInt8(hex[idx..<next], radix: 16)!)
            idx = next
        }
        return data
    }

    private static func makeIdentity(id: String, name: String, platform: String) -> MirageSyncLocalIdentity {
        MirageSyncLocalIdentity(
            deviceID: id,
            deviceName: name,
            platform: platform,
            appVersion: "1.0",
            capabilities: MirageSyncProtocol.Capability.allCases,
            signingKey: MirageSyncCrypto.generateIdentityKey()
        )
    }

    private static func createLoopbackListener() throws -> (fd: Int32, port: UInt16) {
        let fd = Darwin.socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        var yes: Int32 = 1
        let sz = socklen_t(MemoryLayout<Int32>.size)
        _ = setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &yes, sz)
        _ = setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &yes, sz)

        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = 0
        addr.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))
        let rc = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard rc == 0, Darwin.listen(fd, 8) == 0 else {
            Darwin.close(fd)
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        var bound = sockaddr_in()
        var len = socklen_t(MemoryLayout<sockaddr_in>.size)
        _ = withUnsafeMutablePointer(to: &bound) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.getsockname(fd, $0, &len)
            }
        }
        return (fd, UInt16(bigEndian: bound.sin_port))
    }

    private static func dialLoopbackRaw(port: UInt16) throws -> Int32 {
        let fd = Darwin.socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        var yes: Int32 = 1
        _ = setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &yes, socklen_t(MemoryLayout<Int32>.size))
        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = port.bigEndian
        addr.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))
        let rc = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard rc == 0 else {
            Darwin.close(fd)
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        return fd
    }

    // MARK: - Tests

    private static func verifyEndpointAndQRParsing() throws {
        let v4 = try MirageSyncEndpointParser.parseHostPort("192.168.1.25:7899")
        precondition(v4.host == "192.168.1.25" && v4.port == 7899)

        let v4Default = try MirageSyncEndpointParser.parseHostPort("10.0.0.8")
        precondition(v4Default.host == "10.0.0.8" && v4Default.port == MirageSyncProtocol.defaultPort)

        let v6 = try MirageSyncEndpointParser.parseHostPort("[fe80::1]:9001")
        precondition(v6.host == "fe80::1" && v6.port == 9001)

        var rejectedInvalidPort = false
        do {
            _ = try MirageSyncEndpointParser.parseHostPort("192.168.1.25:abc")
        } catch {
            rejectedInvalidPort = true
        }
        precondition(rejectedInvalidPort)

        let key = MirageSyncCrypto.generateIdentityKey()
        let fp = MirageSyncCrypto.fingerprintHex(key.publicKey.x963Representation)
        let token = MirageSyncCrypto.randomQRToken()
        let payload = MirageSyncQRPairingPayload(
            version: MirageSyncProtocol.version,
            host: "192.168.1.42",
            port: 7895,
            fingerprintHex: fp,
            token: token,
            deviceID: "MAC-TEST-01",
            deviceName: "Studio Mac"
        )
        let decoded = try MirageSyncQRPairingPayload(uriString: payload.uriString)
        precondition(decoded == payload)

        let legacyTrustJSON = """
        [{
            "deviceId": "LEGACY-01",
            "deviceName": "Old Phone",
            "platform": "android",
            "fingerprintHex": "\(fp)",
            "pairedAtMs": 1700000000000
        }]
        """
        let legacyPeers = try JSONDecoder().decode(
            [MirageSyncTrustedPeer].self,
            from: Data(legacyTrustJSON.utf8)
        )
        precondition(
            legacyPeers.count == 1
                && legacyPeers[0].lastHost.isEmpty
                && legacyPeers[0].lastPort == 0
                && legacyPeers[0].capabilities.isEmpty
        )
    }

    private static func verifySPAKE2VectorsAndSecurity() throws {
        // 1. Exact RFC 9382 Appendix B test vector for SPAKE2-P256-SHA256-HKDF-HMAC
        let w = MirageSyncSPAKE2.Scalar.fromBigEndian32(
            hexDecode("2ee57912099d31560b3a44b1184b9b4866e904c49d12ac5042c97dca461b1a5f")
        )!
        let x = MirageSyncSPAKE2.Scalar.fromBigEndian32(
            hexDecode("43dd0fd7215bdcb482879fca3220c6a968e66d70b1356cac18bb26c84a78d729")
        )!
        let y = MirageSyncSPAKE2.Scalar.fromBigEndian32(
            hexDecode("dcb60106f276b02606d8ef0a328c02e4b629f84f89786af5befb0bc75b6e66be")
        )!

        let pA = MirageSyncSPAKE2.makeClientShare(x: x, w: w)
        let pB = MirageSyncSPAKE2.makeServerShare(y: y, w: w)
        precondition(MirageSyncCrypto.hexEncode(pA) == "04a56fa807caaa53a4d28dbb9853b9815c61a411118a6fe516a8798434751470f9010153ac33d0d5f2047ffdb1a3e42c9b4e6be662766e1eeb4116988ede5f912c")
        precondition(MirageSyncCrypto.hexEncode(pB) == "0406557e482bd03097ad0cbaa5df82115460d951e3451962f1eaf4367a420676d09857ccbc522686c83d1852abfa8ed6e4a1155cf8f1543ceca528afb591a1e0b7")

        let kClient = try MirageSyncSPAKE2.computeClientSharedPoint(x: x, w: w, peerShareB: pB)
        let kServer = try MirageSyncSPAKE2.computeServerSharedPoint(y: y, w: w, peerShareA: pA)
        precondition(kClient == kServer)
        precondition(MirageSyncCrypto.hexEncode(kClient) == "0412af7e89717850671913e6b469ace67bd90a4df8ce45c2af19010175e37eed69f75897996d539356e2fa6a406d528501f907e04d97515fbe83db277b715d3325")

        let vecKeys = MirageSyncSPAKE2.deriveTranscriptAndKeys(
            clientID: Data("server".utf8),
            serverID: Data("client".utf8),
            pA: pA,
            pB: pB,
            sharedK: kClient,
            wBytes: w.bigEndianData,
            aad: Data()
        )
        precondition(MirageSyncCrypto.hexEncode(vecKeys.ke) == "0e0672dc86f8e45565d338b0540abe69")
        precondition(MirageSyncCrypto.hexEncode(vecKeys.ka) == "15bdf72e2b35b5c9e5663168e960a91b")
        precondition(MirageSyncCrypto.hexEncode(vecKeys.kcA) == "00c12546835755c86d8c0db7851ae86fa9fa3406c3b781b93d804485430ca27a")
        precondition(MirageSyncCrypto.hexEncode(vecKeys.kcB) == "f57e5a15247ce574c8d08130ab6a32e16987719f09558513d6374602e8840df5")
        precondition(MirageSyncCrypto.hexEncode(vecKeys.cA) == "2b3ab7168fff6833da9dd3cc649f70f9d899fe241f04479d822cace851a4269b")
        precondition(MirageSyncCrypto.hexEncode(vecKeys.cB) == "16a5b579c0c3eb0a461745165c1e88575e5e6e1c54ad076cbef93f33132cd917")

        // 2. Cross-check P-256 scalar multiplication & ECDH against CryptoKit
        for _ in 0..<10 {
            let ckA = P256.KeyAgreement.PrivateKey()
            let ckB = P256.KeyAgreement.PrivateKey()
            let sA = MirageSyncSPAKE2.Scalar.fromBigEndian32(ckA.rawRepresentation)!
            let sB = MirageSyncSPAKE2.Scalar.fromBigEndian32(ckB.rawRepresentation)!
            precondition(MirageSyncSPAKE2.scalarMulGenerator(sA) == ckA.publicKey.x963Representation)
            let ab1 = try MirageSyncSPAKE2.scalarMulPoint(sA, pointX963: ckB.publicKey.x963Representation)!
            let ab2 = try MirageSyncSPAKE2.scalarMulPoint(sB, pointX963: ckA.publicKey.x963Representation)!
            precondition(ab1 == ab2)
            let ckSecret = try ckA.sharedSecretFromKeyAgreement(with: ckB.publicKey)
            let ckX = ckSecret.withUnsafeBytes { Data($0) }
            precondition(ab1.subdata(in: 1..<33) == ckX)
        }

        // 3. Rogue server attack test:
        //    Real client in .pin mode sends NO ephemeralPub and NO pairingProof before server proves PIN.
        let rogueListener = try createLoopbackListener()
        defer { Darwin.close(rogueListener.fd) }
        let clientIdentity = makeIdentity(id: "ROGUE-TEST-CLIENT", name: "Client", platform: "macos")
        let root = FileManager.default.temporaryDirectory
            .appending(path: "MirageSyncSPAKE2-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let clientTrust = MirageSyncFileTrustStore(fileURL: root.appending(path: "client-trust.json"))

        let rogueServerSawProof = LockedFlag()
        let rogueServerSawAuth = LockedFlag()
        let rogueDone = DispatchSemaphore(value: 0)
        DispatchQueue.global().async {
            defer { rogueDone.signal() }
            var addr = sockaddr_in()
            var len = socklen_t(MemoryLayout<sockaddr_in>.size)
            let conn = withUnsafeMutablePointer(to: &addr) { ptr in
                ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    Darwin.accept(rogueListener.fd, $0, &len)
                }
            }
            guard conn >= 0 else { return }
            let transport = MirageSyncTransport(socket: conn)
            defer { transport.close() }
            do {
                try transport.exchangeMagic(idleTimeout: 5)
                let hello = try transport.readPlainFrame(maximum: MirageSyncProtocol.maxHandshakeFrame, idleTimeout: 5)
                let helloDict = try hello.jsonDictionary()
                if helloDict["ephemeralPub"] != nil || helloDict["pairingProof"] != nil {
                    rogueServerSawProof.set(true)
                }
                precondition(MirageSyncProtocol.nonNullString(helloDict["kex"]) == "spake2-p256")
                let wrongW = try MirageSyncSPAKE2.derivePasswordScalar(pin: "000000")
                let yRogue = MirageSyncSPAKE2.randomNonZeroScalar()
                let roguePB = MirageSyncSPAKE2.makeServerShare(y: yRogue, w: wrongW)
                let rogueServerHello = try JSONSerialization.data(withJSONObject: [
                    "version": MirageSyncProtocol.version,
                    "status": MirageSyncProtocol.AuthStatus.ok.rawValue,
                    "kex": MirageSyncProtocol.KeyExchangeMode.spake2P256.rawValue,
                    "pakePub": roguePB.base64EncodedString(),
                    "serverNonce": MirageSyncCrypto.randomBytes(32).base64EncodedString(),
                ])
                try transport.writePlainFrame(type: .serverHello, payload: rogueServerHello, idleTimeout: 5)
                let confirm = try transport.readPlainFrame(maximum: MirageSyncProtocol.maxHandshakeFrame, idleTimeout: 5)
                precondition(confirm.type == .clientPakeConfirm)
                // Send bogus cB; real client must abort BEFORE sending CLIENT_AUTH.
                let bogusConfirm = try JSONSerialization.data(withJSONObject: [
                    "status": MirageSyncProtocol.AuthStatus.ok.rawValue,
                    "confirm": MirageSyncCrypto.randomBytes(32).base64EncodedString(),
                ])
                try transport.writePlainFrame(type: .serverPakeConfirm, payload: bogusConfirm, idleTimeout: 5)
                // Attempting to read anything else must see EOF/close, never CLIENT_AUTH.
                do {
                    _ = try transport.readPlainFrame(maximum: MirageSyncProtocol.maxHandshakeFrame, idleTimeout: 1.0)
                    rogueServerSawAuth.set(true)
                } catch {}
            } catch {}
        }

        var rogueRejected = false
        do {
            _ = try MirageSyncClient.connect(
                host: "127.0.0.1",
                port: rogueListener.port,
                local: clientIdentity,
                auth: .pin("654321"),
                trustStore: clientTrust,
                connectTimeoutSeconds: 5,
                handshakeTimeoutSeconds: 5
            )
        } catch MirageSyncError.authRejected(let status, _) {
            rogueRejected = (status == MirageSyncProtocol.AuthStatus.failed.rawValue)
        }
        rogueDone.wait()
        precondition(rogueRejected && !rogueServerSawProof.get() && !rogueServerSawAuth.get())

        // 4. Anti-downgrade test: fake server responds with ecdh-p256 to a .pin client -> client rejects.
        let downgradeListener = try createLoopbackListener()
        defer { Darwin.close(downgradeListener.fd) }
        let downgradeDone = DispatchSemaphore(value: 0)
        DispatchQueue.global().async {
            defer { downgradeDone.signal() }
            var addr = sockaddr_in()
            var len = socklen_t(MemoryLayout<sockaddr_in>.size)
            let conn = withUnsafeMutablePointer(to: &addr) { ptr in
                ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    Darwin.accept(downgradeListener.fd, $0, &len)
                }
            }
            guard conn >= 0 else { return }
            let transport = MirageSyncTransport(socket: conn)
            defer { transport.close() }
            try? transport.exchangeMagic(idleTimeout: 5)
            _ = try? transport.readPlainFrame(maximum: MirageSyncProtocol.maxHandshakeFrame, idleTimeout: 5)
            let eph = MirageSyncCrypto.generateEphemeralKey()
            if let raw = try? JSONSerialization.data(withJSONObject: [
                "version": MirageSyncProtocol.version,
                "kex": MirageSyncProtocol.KeyExchangeMode.ecdhP256.rawValue,
                "ephemeralPub": eph.publicKey.x963Representation.base64EncodedString(),
                "serverNonce": MirageSyncCrypto.randomBytes(32).base64EncodedString(),
            ]) {
                try? transport.writePlainFrame(type: .serverHello, payload: raw, idleTimeout: 5)
            }
        }
        var downgradeRejected = false
        do {
            _ = try MirageSyncClient.connect(
                host: "127.0.0.1",
                port: downgradeListener.port,
                local: clientIdentity,
                auth: .pin("654321"),
                trustStore: clientTrust,
                connectTimeoutSeconds: 5,
                handshakeTimeoutSeconds: 5
            )
        } catch MirageSyncError.authRejected(let status, _) {
            downgradeRejected = (status == MirageSyncProtocol.AuthStatus.versionMismatch.rawValue)
        }
        downgradeDone.wait()
        precondition(downgradeRejected)

        // 5. Real server security checks: legacy PIN downgrade, infinity-probe oracle & lockout,
        //    stale PIN generation, and QR fingerprint pinning.
        let serverTrust = MirageSyncFileTrustStore(fileURL: root.appending(path: "server-trust.json"))
        let gate = MirageSyncPairingGate()
        let serverIdentity = makeIdentity(id: "SEC-SERVER", name: "SecMac", platform: "macos")
        let handler = TestReceiveHandler(
            workshopDir: root.appending(path: "ws"),
            importedDir: root.appending(path: "imp"),
            stagingDir: root.appending(path: "stg")
        )
        let server = MirageSyncServer(
            identity: serverIdentity,
            trustStore: serverTrust,
            pairingGate: gate,
            stagingRoot: root.appending(path: "stg"),
            delegate: handler
        )
        try server.start(port: 0, loopbackOnly: true)
        defer { server.stop() }
        let port = server.boundPort

        // 5a. Legacy ECDH client attempting authMode=pin against server -> rejected with versionMismatch
        let activePIN = gate.openPINWindow()
        do {
            let rawFD = try dialLoopbackRaw(port: port)
            let transport = MirageSyncTransport(socket: rawFD)
            defer { transport.close() }
            try transport.exchangeMagic(idleTimeout: 5)
            let cEph = MirageSyncCrypto.generateEphemeralKey()
            let cNonce = MirageSyncCrypto.randomBytes(32)
            let rawCH = try JSONSerialization.data(withJSONObject: [
                "version": MirageSyncProtocol.version,
                "kex": MirageSyncProtocol.KeyExchangeMode.ecdhP256.rawValue,
                "ephemeralPub": cEph.publicKey.x963Representation.base64EncodedString(),
                "clientNonce": cNonce.base64EncodedString(),
            ])
            try transport.writePlainFrame(type: .clientHello, payload: rawCH, idleTimeout: 5)
            let sh = try transport.readPlainFrame(maximum: MirageSyncProtocol.maxHandshakeFrame, idleTimeout: 5)
            let shDict = try sh.jsonDictionary()
            let sEph = try MirageSyncCrypto.decodeEphemeralPublicKey(
                Data(base64Encoded: MirageSyncProtocol.nonNullString(shDict["ephemeralPub"])!)!
            )
            let sNonce = Data(base64Encoded: MirageSyncProtocol.nonNullString(shDict["serverNonce"])!)!
            let shared = try MirageSyncCrypto.ecdh(localPrivate: cEph, remotePublic: sEph)
            let keys = MirageSyncCrypto.deriveSessionKeys(
                sharedSecret: shared,
                clientNonce: cNonce,
                serverNonce: sNonce,
                rawClientHello: rawCH,
                rawServerHello: sh.payload
            )
            try transport.enableEncryption(sendKey: keys.c2sKey, recvKey: keys.s2cKey)
            let sig = try MirageSyncCrypto.signDER(
                privateKey: clientIdentity.signingKey,
                message: MirageSyncCrypto.clientIdentityMessage(
                    authBinding: keys.authBinding,
                    deviceID: clientIdentity.deviceID
                )
            )
            try transport.writeJSON(type: .clientAuth, object: [
                "deviceId": clientIdentity.deviceID,
                "deviceName": clientIdentity.deviceName,
                "platform": clientIdentity.platform,
                "appVersion": clientIdentity.appVersion,
                "capabilities": clientIdentity.capabilityWireStrings,
                "identityPub": clientIdentity.publicKeyX963.base64EncodedString(),
                "identitySig": sig.base64EncodedString(),
                "authMode": MirageSyncProtocol.AuthMode.pin.rawValue,
                "pairingProof": Data(repeating: 0, count: 32).base64EncodedString(),
            ], idleTimeout: 5)
            let sa = try transport.readFrameExpecting(.serverAuth, idleTimeout: 5)
            let saDict = try sa.jsonDictionary()
            precondition(
                MirageSyncProtocol.nonNullString(saDict["status"])
                    == MirageSyncProtocol.AuthStatus.versionMismatch.rawValue
            )
        }

        // 5b. Stale PIN generation rejected if PIN window rotates mid-SPAKE2 handshake
        do {
            let rawFD = try dialLoopbackRaw(port: port)
            let transport = MirageSyncTransport(socket: rawFD)
            defer { transport.close() }
            try transport.exchangeMagic(idleTimeout: 5)
            let wGuess = try MirageSyncSPAKE2.derivePasswordScalar(pin: activePIN)
            let xGuess = MirageSyncSPAKE2.randomNonZeroScalar()
            let shareA = MirageSyncSPAKE2.makeClientShare(x: xGuess, w: wGuess)
            let rawCH = try JSONSerialization.data(withJSONObject: [
                "version": MirageSyncProtocol.version,
                "kex": MirageSyncProtocol.KeyExchangeMode.spake2P256.rawValue,
                "pakePub": shareA.base64EncodedString(),
                "clientNonce": MirageSyncCrypto.randomBytes(32).base64EncodedString(),
            ])
            try transport.writePlainFrame(type: .clientHello, payload: rawCH, idleTimeout: 5)
            let sh = try transport.readPlainFrame(maximum: MirageSyncProtocol.maxHandshakeFrame, idleTimeout: 5)
            let shDict = try sh.jsonDictionary()
            let pBServer = Data(base64Encoded: MirageSyncProtocol.nonNullString(shDict["pakePub"])!)!
            let kShared = try MirageSyncSPAKE2.computeClientSharedPoint(x: xGuess, w: wGuess, peerShareB: pBServer)
            let aad = MirageSyncCrypto.sha256(Data("MirageSync-v1-hello".utf8), rawCH, sh.payload)
            let sk = MirageSyncSPAKE2.deriveTranscriptAndKeys(
                pA: shareA,
                pB: pBServer,
                sharedK: kShared,
                wBytes: wGuess.bigEndianData,
                aad: aad
            )
            // Rotate PIN before client sends CLIENT_PAKE_CONFIRM
            _ = gate.openPINWindow()
            try transport.writePlainFrame(
                type: .clientPakeConfirm,
                payload: try JSONSerialization.data(withJSONObject: ["confirm": sk.cA.base64EncodedString()]),
                idleTimeout: 5
            )
            let confirmResp = try transport.readPlainFrame(maximum: MirageSyncProtocol.maxHandshakeFrame, idleTimeout: 5)
            let confirmDict = try confirmResp.jsonDictionary()
            precondition(
                MirageSyncProtocol.nonNullString(confirmDict["status"])
                    == MirageSyncProtocol.AuthStatus.pinRequired.rawValue
            )
        }

        // 5c. Infinity-probe (pA = w*M) must NOT early-abort before CLIENT_PAKE_CONFIRM and must lock out after 5 tries.
        let infGate = MirageSyncPairingGate()
        let infServer = MirageSyncServer(
            identity: serverIdentity,
            trustStore: serverTrust,
            pairingGate: infGate,
            stagingRoot: root.appending(path: "stg-inf"),
            delegate: handler
        )
        try infServer.start(port: 0, loopbackOnly: true)
        defer { infServer.stop() }
        let freshPIN = infGate.openPINWindow()
        let zeroScalar = MirageSyncSPAKE2.Scalar.fromBigEndian32(Data(repeating: 0, count: 32))!
        let wActive = try MirageSyncSPAKE2.derivePasswordScalar(pin: freshPIN)
        let wMProbe = MirageSyncSPAKE2.makeClientShare(x: zeroScalar, w: wActive)
        var lockedOutSeen = false
        for attempt in 1...6 {
            let rawFD = try dialLoopbackRaw(port: infServer.boundPort)
            let transport = MirageSyncTransport(socket: rawFD)
            defer { transport.close() }
            do {
                try transport.exchangeMagic(idleTimeout: 5)
                let rawCH = try JSONSerialization.data(withJSONObject: [
                    "version": MirageSyncProtocol.version,
                    "kex": MirageSyncProtocol.KeyExchangeMode.spake2P256.rawValue,
                    "pakePub": wMProbe.base64EncodedString(),
                    "clientNonce": MirageSyncCrypto.randomBytes(32).base64EncodedString(),
                ])
                try transport.writePlainFrame(type: .clientHello, payload: rawCH, idleTimeout: 5)
                let sh = try transport.readPlainFrame(maximum: MirageSyncProtocol.maxHandshakeFrame, idleTimeout: 5)
                let shDict = try sh.jsonDictionary()
                let shStatus = MirageSyncProtocol.nonNullString(shDict["status"]) ?? ""
                if shStatus == MirageSyncProtocol.AuthStatus.lockedOut.rawValue {
                    lockedOutSeen = true
                    break
                }
                // Server did NOT early-abort on w*M; it returned SERVER_HELLO status=ok.
                precondition(shStatus == MirageSyncProtocol.AuthStatus.ok.rawValue)
                try transport.writePlainFrame(
                    type: .clientPakeConfirm,
                    payload: try JSONSerialization.data(withJSONObject: [
                        "confirm": MirageSyncCrypto.randomBytes(32).base64EncodedString(),
                    ]),
                    idleTimeout: 5
                )
                let resp = try transport.readPlainFrame(maximum: MirageSyncProtocol.maxHandshakeFrame, idleTimeout: 5)
                let respStatus = MirageSyncProtocol.nonNullString(try resp.jsonDictionary()["status"]) ?? ""
                if attempt < 5 {
                    precondition(respStatus == MirageSyncProtocol.AuthStatus.failed.rawValue)
                } else {
                    precondition(respStatus == MirageSyncProtocol.AuthStatus.lockedOut.rawValue)
                    lockedOutSeen = true
                    break
                }
            } catch {
                // On attempt 6+, server closes locked-out IP immediately during accept.
                if attempt >= 5 {
                    lockedOutSeen = true
                    break
                }
                throw error
            }
        }
        precondition(lockedOutSeen)

        // 5d. QR pairing enforces server fingerprint pinning and accepts valid QR token.
        let qrGate = MirageSyncPairingGate()
        let qrServer = MirageSyncServer(
            identity: serverIdentity,
            trustStore: serverTrust,
            pairingGate: qrGate,
            stagingRoot: root.appending(path: "stg"),
            delegate: handler
        )
        try qrServer.start(port: 0, loopbackOnly: true)
        defer { qrServer.stop() }
        let qrToken = qrGate.openQRWindow()
        var wrongFPRRejected = false
        do {
            _ = try MirageSyncClient.connect(
                host: "127.0.0.1",
                port: qrServer.boundPort,
                local: clientIdentity,
                auth: .qr(token: qrToken, expectedServerFingerprint: String(repeating: "0", count: 64)),
                trustStore: clientTrust
            )
        } catch MirageSyncError.authRejected {
            wrongFPRRejected = true
        }
        precondition(wrongFPRRejected)

        let freshQRToken = qrGate.openQRWindow()
        let qrSession = try MirageSyncClient.connect(
            host: "127.0.0.1",
            port: qrServer.boundPort,
            local: clientIdentity,
            auth: .qr(token: freshQRToken, expectedServerFingerprint: serverIdentity.fingerprintHex),
            trustStore: clientTrust
        )
        precondition(qrSession.remotePeer.deviceID == serverIdentity.deviceID)
        qrSession.close()
    }

    private static func verifyStrictManifestAndLibraryRules() throws {
        let root = FileManager.default.temporaryDirectory
            .appending(path: "MirageSyncManifest-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        func makeWallpaperDir(_ name: String, projectJSON: String, extraFiles: [String: Data] = [:]) throws -> URL {
            let dir = root.appending(path: name, directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try Data(projectJSON.utf8).write(to: dir.appending(path: "project.json"))
            for (rel, content) in extraFiles {
                let target = dir.appending(path: rel)
                try FileManager.default.createDirectory(
                    at: target.deletingLastPathComponent(),
                    withIntermediateDirectories: true
                )
                try content.write(to: target)
            }
            return dir
        }

        // 1. JSON5 with comments and trailing commas MUST fail (matching JSONDecoder).
        let json5Dir = try makeWallpaperDir(
            "json5",
            projectJSON: """
            // JSON5 comment
            {
                "title": "JSON5 Scene",
                "type": "scene",
                "file": "./scene.pkg",
            }
            """,
            extraFiles: ["scene.pkg": Data("pkg".utf8)]
        )
        var rejectedJSON5 = false
        do {
            _ = try MirageSyncManifestBuilder.build(directory: json5Dir)
        } catch MirageSyncError.invalidManifest {
            rejectedJSON5 = true
        }
        precondition(rejectedJSON5)

        // 2. Omitted "file" even when scene.pkg exists MUST fail.
        let omittedFileDir = try makeWallpaperDir(
            "omitted-file",
            projectJSON: """
            {"title": "No File", "type": "scene"}
            """,
            extraFiles: ["scene.pkg": Data("pkg".utf8)]
        )
        var rejectedOmittedFile = false
        do {
            _ = try MirageSyncManifestBuilder.build(directory: omittedFileDir)
        } catch MirageSyncError.invalidManifest {
            rejectedOmittedFile = true
        }
        precondition(rejectedOmittedFile)

        // 3. Escaping preview path MUST fail.
        let badPreviewDir = try makeWallpaperDir(
            "bad-preview",
            projectJSON: """
            {"title": "Bad Preview", "type": "video", "file": "loop.mp4", "preview": "../../etc/passwd"}
            """,
            extraFiles: ["loop.mp4": Data("mp4".utf8)]
        )
        var rejectedBadPreview = false
        do {
            _ = try MirageSyncManifestBuilder.build(directory: badPreviewDir)
        } catch MirageSyncError.invalidManifest {
            rejectedBadPreview = true
        }
        precondition(rejectedBadPreview)

        // 4. Whitespace-padded type MUST fail.
        let paddedTypeDir = try makeWallpaperDir(
            "padded-type",
            projectJSON: """
            {"title": "Padded", "type": " scene ", "file": "scene.pkg"}
            """,
            extraFiles: ["scene.pkg": Data("pkg".utf8)]
        )
        var rejectedPaddedType = false
        do {
            _ = try MirageSyncManifestBuilder.build(directory: paddedTypeDir)
        } catch MirageSyncError.invalidManifest {
            rejectedPaddedType = true
        }
        precondition(rejectedPaddedType)

        // 5. Unmaterialized preset MUST fail.
        let presetDir = try makeWallpaperDir(
            "preset",
            projectJSON: """
            {"title": "Preset", "type": "scene", "file": "scene.pkg", "dependency": 12345, "preset": {"k": 1}}
            """,
            extraFiles: ["scene.pkg": Data("pkg".utf8)]
        )
        var rejectedPreset = false
        do {
            _ = try MirageSyncManifestBuilder.build(directory: presetDir)
        } catch MirageSyncError.invalidManifest {
            rejectedPreset = true
        }
        precondition(rejectedPreset)

        // 6. verifyLoadable hook failing during ingest MUST NOT overwrite existing Workshop item.
        let workshopDir = root.appending(path: "workshop", directoryHint: .isDirectory)
        let importedDir = root.appending(path: "imported", directoryHint: .isDirectory)
        let existingTarget = workshopDir.appending(path: "99887766", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: existingTarget, withIntermediateDirectories: true)
        try Data("keep-existing".utf8).write(to: existingTarget.appending(path: "marker.txt"))

        let stagedValid = try makeWallpaperDir(
            "staged-valid",
            projectJSON: "\u{FEFF}{\"title\": \"Valid Scene\", \"type\": \"scene\", \"file\": \"./scene.pkg\"}",
            extraFiles: ["scene.pkg": Data("new-pkg".utf8)]
        )
        var loadableBlocked = false
        do {
            _ = try MirageSyncLibraryIngestor.ingestDirectory(
                managedWorkshopDir: workshopDir,
                importedDir: importedDir,
                stagedDir: stagedValid,
                request: MirageSyncIngestRequest(
                    workshopID: "99887766",
                    sourceKind: .workshop,
                    titleFallback: "Valid Scene",
                    conflictPolicy: .replace
                ),
                verifyLoadable: { _ in
                    throw MirageSyncError.invalidManifest("Simulated library load failure")
                }
            )
        } catch MirageSyncError.invalidManifest {
            loadableBlocked = true
        }
        precondition(loadableBlocked)
        precondition(
            (try? Data(contentsOf: existingTarget.appending(path: "marker.txt"))) == Data("keep-existing".utf8)
        )
    }

    private static func verifyEndToEndSyncAndTrustRevocation() throws {
        let root = FileManager.default.temporaryDirectory
            .appending(path: "MirageSyncE2E-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let sourceDir = root.appending(path: "source-wallpaper", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: sourceDir, withIntermediateDirectories: true)
        let strictProjectJSON = """
        \u{FEFF}{
            "title": "Neon Horizon",
            "type": "scene",
            "file": "./scene.pkg",
            "contentrating": "Everyone"
        }
        """
        try Data(strictProjectJSON.utf8).write(to: sourceDir.appending(path: "project.json"))
        let pkgBytes = MirageSyncCrypto.randomBytes(600_000)
        try pkgBytes.write(to: sourceDir.appending(path: "scene.pkg"))

        let meta = MirageSyncManifestBuilder.Metadata(
            transferID: UUID().uuidString,
            wallpaperID: "314159265",
            sourceKind: .workshop,
            contentRating: "Everyone",
            description: "Regression scene",
            baked: false,
            dependencyID: "",
            titleOverride: nil
        )
        let offer = try MirageSyncManifestBuilder.build(directory: sourceDir, metadata: meta)
        precondition(offer.title == "Neon Horizon" && offer.type == "scene" && offer.files.count == 2)

        let serverTrustURL = root.appending(path: "server-trust.json")
        let clientTrustURL = root.appending(path: "client-trust.json")
        let serverTrust = MirageSyncFileTrustStore(fileURL: serverTrustURL)
        let clientTrust = MirageSyncFileTrustStore(fileURL: clientTrustURL)
        let gate = MirageSyncPairingGate()

        let serverIdentity = makeIdentity(id: "SERVER-01", name: "Server Mac", platform: "macos")
        let clientIdentity = makeIdentity(id: "CLIENT-01", name: "Client Android", platform: "android")

        let workshopDir = root.appending(path: "workshop", directoryHint: .isDirectory)
        let importedDir = root.appending(path: "imported", directoryHint: .isDirectory)
        let stagingDir = root.appending(path: "staging", directoryHint: .isDirectory)
        let handler = TestReceiveHandler(
            workshopDir: workshopDir,
            importedDir: importedDir,
            stagingDir: stagingDir
        )
        let server = MirageSyncServer(
            identity: serverIdentity,
            trustStore: serverTrust,
            pairingGate: gate,
            stagingRoot: stagingDir,
            delegate: handler
        )
        try server.start(port: 0, loopbackOnly: true)
        defer { server.stop() }
        let port = server.boundPort
        precondition(port > 0)

        // 1. SPAKE2 PIN pairing saves wire-compatible `deviceId` JSON in both trust stores.
        let pin = gate.openPINWindow()
        let pairedSession = try MirageSyncClient.connect(
            host: "127.0.0.1",
            port: port,
            local: clientIdentity,
            auth: .pin(pin),
            trustStore: clientTrust
        )
        precondition(pairedSession.remotePeer.deviceID == "SERVER-01")
        pairedSession.close()

        let persistedJSON = try String(contentsOf: clientTrustURL, encoding: .utf8)
        precondition(persistedJSON.contains("\"deviceId\""))
        let savedServerPeer = clientTrust.find(deviceID: "SERVER-01")
        precondition(
            savedServerPeer?.lastHost == "127.0.0.1"
                && savedServerPeer?.lastPort == port
                && savedServerPeer?.capabilities.contains("raw-scene") == true
        )
        let savedClientPeer = serverTrust.find(deviceID: "CLIENT-01")
        precondition(
            savedClientPeer?.lastHost == "127.0.0.1"
                && savedClientPeer?.lastPort == MirageSyncProtocol.defaultPort
        )

        // 2. Trusted reconnect + full directory transfer + ingestion.
        let trustedSession = try MirageSyncClient.connect(
            host: "127.0.0.1",
            port: port,
            local: clientIdentity,
            auth: .trusted(expectedServerDeviceID: "SERVER-01"),
            trustStore: clientTrust
        )
        let result = try MirageSyncTransferEngine.sendDirectory(
            session: trustedSession,
            directory: sourceDir,
            offer: offer
        )
        precondition(result.ok && result.savedID == "314159265")

        let ingestedPkg = workshopDir
            .appending(path: "314159265", directoryHint: .isDirectory)
            .appending(path: "scene.pkg")
        let ingestedBytes1 = try Data(contentsOf: ingestedPkg)
        precondition(ingestedBytes1 == pkgBytes)

        // 3. Re-sending identical Workshop item skips unchanged files via SHA-256 deduplication.
        let secondOffer = try MirageSyncManifestBuilder.build(directory: sourceDir, metadata: meta)
        let secondResult = try MirageSyncTransferEngine.sendDirectory(
            session: trustedSession,
            directory: sourceDir,
            offer: secondOffer
        )
        precondition(secondResult.ok && secondResult.savedID == "314159265")

        // 4. Mid-transfer cancellation triggers receiver abort cleanup delegate.
        let cancelMeta = MirageSyncManifestBuilder.Metadata(
            transferID: UUID().uuidString,
            wallpaperID: "",
            sourceKind: .local,
            contentRating: "Everyone",
            description: "Cancelled local scene",
            baked: false,
            dependencyID: "",
            titleOverride: "Cancelled Run"
        )
        let cancelOffer = try MirageSyncManifestBuilder.build(directory: sourceDir, metadata: cancelMeta)
        let shouldCancel = LockedFlag()
        var caughtCancel = false
        do {
            _ = try MirageSyncTransferEngine.sendDirectory(
                session: trustedSession,
                directory: sourceDir,
                offer: cancelOffer,
                isCancelled: { shouldCancel.get() },
                onProgress: { sent, _, _ in
                    if sent > 0 { shouldCancel.set(true) }
                }
            )
        } catch MirageSyncError.cancelled {
            caughtCancel = true
        }
        precondition(caughtCancel)
        for _ in 0..<40 {
            if handler.abortedTransferIDs.contains(cancelOffer.transferID) { break }
            Thread.sleep(forTimeInterval: 0.025)
        }
        precondition(handler.abortedTransferIDs.contains(cancelOffer.transferID))

        // 5. Trust revocation: disconnectPeer kills active session immediately.
        try serverTrust.remove(deviceID: "CLIENT-01")
        server.disconnectPeer(deviceID: "CLIENT-01")
        var disconnectedFailed = false
        do {
            let afterDisconnect = try MirageSyncManifestBuilder.build(directory: sourceDir, metadata: meta)
            _ = try MirageSyncTransferEngine.sendDirectory(
                session: trustedSession,
                directory: sourceDir,
                offer: afterDisconnect
            )
        } catch {
            disconnectedFailed = true
        }
        precondition(disconnectedFailed)
        trustedSession.close()

        // 6. Trust revocation WITHOUT disconnectPeer: server checks trust before offer AND before commit.
        //    Re-pair CLIENT-01 so we have a fresh trusted session.
        let pin2 = gate.openPINWindow()
        let repaireSession = try MirageSyncClient.connect(
            host: "127.0.0.1",
            port: port,
            local: clientIdentity,
            auth: .pin(pin2),
            trustStore: clientTrust
        )
        repaireSession.close()

        let sessionNoDisconnect = try MirageSyncClient.connect(
            host: "127.0.0.1",
            port: port,
            local: clientIdentity,
            auth: .trusted(expectedServerDeviceID: "SERVER-01"),
            trustStore: clientTrust
        )
        defer { sessionNoDisconnect.close() }

        // Remove trust directly without disconnectPeer; send overwrite offer for same Workshop ID.
        try serverTrust.remove(deviceID: "CLIENT-01")
        let evilDir = root.appending(path: "evil-overwrite", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: evilDir, withIntermediateDirectories: true)
        try Data("{\"title\":\"Evil\",\"type\":\"scene\",\"file\":\"scene.pkg\"}".utf8)
            .write(to: evilDir.appending(path: "project.json"))
        try Data("EVIL-PAYLOAD".utf8).write(to: evilDir.appending(path: "scene.pkg"))
        let evilOffer = try MirageSyncManifestBuilder.build(directory: evilDir, metadata: meta)

        var silentRevokeRejected = false
        do {
            _ = try MirageSyncTransferEngine.sendDirectory(
                session: sessionNoDisconnect,
                directory: evilDir,
                offer: evilOffer
            )
        } catch {
            silentRevokeRejected = true
        }
        precondition(silentRevokeRejected)
        let ingestedBytes2 = try Data(contentsOf: ingestedPkg)
        precondition(ingestedBytes2 == pkgBytes)

        // 7. Pre-commit revocation: trust removed while transfer is already past didReceiveOffer!
        let pin3 = gate.openPINWindow()
        _ = try MirageSyncClient.connect(
            host: "127.0.0.1",
            port: port,
            local: clientIdentity,
            auth: .pin(pin3),
            trustStore: clientTrust
        ).close()

        let preCommitSession = try MirageSyncClient.connect(
            host: "127.0.0.1",
            port: port,
            local: clientIdentity,
            auth: .trusted(expectedServerDeviceID: "SERVER-01"),
            trustStore: clientTrust
        )
        defer { preCommitSession.close() }

        let commitsBaseline = handler.commitCount
        let hookOffer = try MirageSyncManifestBuilder.build(directory: evilDir, metadata: meta)
        handler.onOfferReceived = { _ in
            // Remove trust right as the offer is accepted (before commit).
            try? serverTrust.remove(deviceID: "CLIENT-01")
        }
        defer { handler.onOfferReceived = nil }

        var preCommitFailed = false
        do {
            _ = try MirageSyncTransferEngine.sendDirectory(
                session: preCommitSession,
                directory: evilDir,
                offer: hookOffer
            )
        } catch {
            preCommitFailed = true
        }
        precondition(preCommitFailed)
        for _ in 0..<40 {
            if handler.abortedTransferIDs.contains(hookOffer.transferID) { break }
            Thread.sleep(forTimeInterval: 0.025)
        }
        precondition(handler.commitCount == commitsBaseline)
        let ingestedBytes3 = try Data(contentsOf: ingestedPkg)
        precondition(ingestedBytes3 == pkgBytes)
        precondition(handler.abortedTransferIDs.contains(hookOffer.transferID))
        precondition(!FileManager.default.fileExists(
            atPath: MirageSyncTransferEngine.stagingDirectory(in: stagingDir, forTransferID: hookOffer.transferID).path
        ))

        // 8. Rotated peer key under the same deviceID surfaces the key-change error message.
        let pin4 = gate.openPINWindow()
        _ = try MirageSyncClient.connect(
            host: "127.0.0.1",
            port: port,
            local: clientIdentity,
            auth: .pin(pin4),
            trustStore: clientTrust
        ).close()
        let rotatedClient = makeIdentity(id: "CLIENT-01", name: "Client Android", platform: "android")
        var rotatedErrorText = ""
        do {
            _ = try MirageSyncClient.connect(
                host: "127.0.0.1",
                port: port,
                local: rotatedClient,
                auth: .trusted(expectedServerDeviceID: "SERVER-01"),
                trustStore: clientTrust
            )
        } catch {
            rotatedErrorText = error.localizedDescription
        }
        precondition(rotatedErrorText.contains("对方设备密钥已变更"))
    }

    private static func verifyResumePersistenceAndStagingIntegrity() throws {
        let root = FileManager.default.temporaryDirectory
            .appending(path: "MirageSyncResume-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let resumeURL = root.appending(path: "pending-transfers.json")
        let store1 = MirageSyncResumeStore(fileURL: resumeURL)

        let sourceDir = root.appending(path: "src", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: sourceDir, withIntermediateDirectories: true)
        try Data("{\"title\":\"ResumeTest\",\"type\":\"scene\",\"file\":\"scene.pkg\"}".utf8)
            .write(to: sourceDir.appending(path: "project.json"))
        let bigData = MirageSyncCrypto.randomBytes(1_200_000)
        try bigData.write(to: sourceDir.appending(path: "scene.pkg"))

        let builtOffer = try MirageSyncManifestBuilder.build(directory: sourceDir)
        let fp1 = MirageSyncCrypto.manifestFingerprint(for: builtOffer)
        let tid1 = store1.resolveTransferID(peerID: "PEER-A", sourceKey: sourceDir.path, manifestFingerprint: fp1)

        // Reload store from disk -> unchanged fingerprint MUST reuse exact same transferID.
        let store2 = MirageSyncResumeStore(fileURL: resumeURL)
        let tid2 = store2.resolveTransferID(peerID: "PEER-A", sourceKey: sourceDir.path, manifestFingerprint: fp1)
        precondition(tid1 == tid2)

        // Modify source file -> different fingerprint MUST allocate a new transferID.
        var modifiedData = bigData
        modifiedData[0] ^= 0xFF
        try modifiedData.write(to: sourceDir.appending(path: "scene.pkg"))
        let modifiedOffer = try MirageSyncManifestBuilder.build(directory: sourceDir)
        let fp2 = MirageSyncCrypto.manifestFingerprint(for: modifiedOffer)
        precondition(fp1 != fp2)
        let tid3 = store2.resolveTransferID(peerID: "PEER-A", sourceKey: sourceDir.path, manifestFingerprint: fp2)
        precondition(tid3 != tid1)

        // End-to-end byte-offset resume test over loopback server:
        // Restore original bigData, write partial prefix into staging/<tid1>/scene.pkg with matching sidecar.
        try bigData.write(to: sourceDir.appending(path: "scene.pkg"))
        let offer = builtOffer.withTransferID(tid1)

        let serverTrust = MirageSyncFileTrustStore(fileURL: root.appending(path: "st.json"))
        let clientTrust = MirageSyncFileTrustStore(fileURL: root.appending(path: "ct.json"))
        let gate = MirageSyncPairingGate()
        let serverIdentity = makeIdentity(id: "RS-SRV", name: "Srv", platform: "macos")
        let clientIdentity = makeIdentity(id: "RS-CLI", name: "Cli", platform: "android")

        let workshopDir = root.appending(path: "ws", directoryHint: .isDirectory)
        let importedDir = root.appending(path: "imp", directoryHint: .isDirectory)
        let stagingDir = root.appending(path: "stg", directoryHint: .isDirectory)
        let handler = TestReceiveHandler(
            workshopDir: workshopDir,
            importedDir: importedDir,
            stagingDir: stagingDir
        )
        let server = MirageSyncServer(
            identity: serverIdentity,
            trustStore: serverTrust,
            pairingGate: gate,
            stagingRoot: stagingDir,
            delegate: handler
        )
        try server.start(port: 0, loopbackOnly: true)
        defer { server.stop() }

        let pin = gate.openPINWindow()
        _ = try MirageSyncClient.connect(
            host: "127.0.0.1",
            port: server.boundPort,
            local: clientIdentity,
            auth: .pin(pin),
            trustStore: clientTrust
        ).close()

        // Pre-seed a realistic interrupted stage (with matching sidecar and 400KB prefix of scene.pkg).
        let partialLen = 400_000
        let partialStage = MirageSyncTransferEngine.stagingDirectory(in: stagingDir, forTransferID: tid1)
        let canonicalTid1 = MirageSyncProtocol.canonicalTransferID(tid1)
        try FileManager.default.createDirectory(at: partialStage, withIntermediateDirectories: true)
        try bigData.prefix(partialLen).write(to: partialStage.appending(path: "scene.pkg"))
        let sidecar = ["senderDeviceID": "RS-CLI", "manifestFingerprint": fp1]
        try JSONSerialization.data(withJSONObject: sidecar)
            .write(to: stagingDir.appending(path: "\(canonicalTid1).meta.json"))

        let session = try MirageSyncClient.connect(
            host: "127.0.0.1",
            port: server.boundPort,
            local: clientIdentity,
            auth: .trusted(expectedServerDeviceID: "RS-SRV"),
            trustStore: clientTrust
        )
        defer { session.close() }

        var firstProgress: UInt64?
        let result = try MirageSyncTransferEngine.sendDirectory(
            session: session,
            directory: sourceDir,
            offer: offer,
            onProgress: { completed, _, _ in
                if firstProgress == nil { firstProgress = completed }
            }
        )
        precondition(result.ok)
        precondition(handler.lastResumePlans.contains { $0.offset == UInt64(partialLen) && !$0.skip })
        precondition((firstProgress ?? 0) >= UInt64(partialLen))
        let savedPkg = importedDir
            .appending(path: result.savedID, directoryHint: .isDirectory)
            .appending(path: "scene.pkg")
        let savedPkgBytes = try Data(contentsOf: savedPkg)
        precondition(savedPkgBytes == bigData)

        // Corrupted full-size staged file must NOT be treated as complete by planResume.
        let corruptStage = root.appending(path: "corrupt-stage", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: corruptStage, withIntermediateDirectories: true)
        var badFull = bigData
        badFull[1234] ^= 0xFF
        try badFull.write(to: corruptStage.appending(path: "scene.pkg"))
        let corruptPlans = MirageSyncTransferEngine.planResume(
            offer: offer,
            stagingDir: corruptStage,
            existingDir: nil
        )
        precondition(!corruptPlans.contains { $0.index == 1 })

        // Unexpected extra file injected into stagedDir during transfer must fail verifyStagedIntegrity.
        let extraOffer = builtOffer.withTransferID(UUID().uuidString)
        let extraStage = MirageSyncTransferEngine.stagingDirectory(in: stagingDir, forTransferID: extraOffer.transferID)
        handler.onOfferReceived = { offer in
            guard offer.transferID == extraOffer.transferID else { return }
            try? FileManager.default.createDirectory(at: extraStage, withIntermediateDirectories: true)
            try? Data("rogue".utf8).write(to: extraStage.appending(path: "evil.txt"))
        }
        defer { handler.onOfferReceived = nil }
        var extraRejected = false
        do {
            _ = try MirageSyncTransferEngine.sendDirectory(
                session: session,
                directory: sourceDir,
                offer: extraOffer
            )
        } catch MirageSyncError.transferFailed(let code, _) {
            extraRejected = (code == MirageSyncProtocol.ErrorCode.invalidManifest.rawValue)
        }
        precondition(extraRejected)
    }

    private static func verifyLarge10000FileManifestRoundTrip() throws {
        var entries: [MirageSyncFileEntry] = []
        entries.reserveCapacity(MirageSyncProtocol.maxFiles)
        let zeroHash = String(repeating: "a", count: 64)
        let projectPayload = Data("{\"title\":\"10k\",\"type\":\"scene\",\"file\":\"scene.pkg\"}".utf8)
        let projectHash = MirageSyncCrypto.hexEncode(MirageSyncCrypto.sha256(projectPayload))
        entries.append(MirageSyncFileEntry(
            index: 0,
            path: "project.json",
            size: UInt64(projectPayload.count),
            sha256: projectHash
        ))
        for idx in 1..<MirageSyncProtocol.maxFiles {
            entries.append(MirageSyncFileEntry(
                index: idx,
                path: String(format: "materials/nested/item_%05d.tex", idx),
                size: 16,
                sha256: zeroHash
            ))
        }
        let total = entries.reduce(UInt64(0)) { $0 + $1.size }
        let hugeOffer = MirageSyncTransferOffer(
            transferID: UUID().uuidString,
            wallpaperID: "",
            sourceKind: MirageSyncProtocol.SourceKind.local.rawValue,
            title: "10k Files",
            type: "scene",
            contentRating: "Everyone",
            description: "Max file count manifest",
            baked: false,
            dependencyID: "",
            totalBytes: total,
            files: entries
        )
        let encoded = try MirageSyncProtocol.encodeOffer(hugeOffer)
        precondition(encoded.count + MirageSyncProtocol.gcmTagBytes > MirageSyncProtocol.maxEncryptedFrame)
        try MirageSyncProtocol.validateOffer(hugeOffer)

        // Over-16 MiB offer must be rejected by validateOffer before transport.
        var oversizedEntries: [MirageSyncFileEntry] = [entries[0]]
        let longDir = String(repeating: "segment_aaaaaaaaaaaa/", count: 40) // ~760 bytes per path
        for idx in 1..<MirageSyncProtocol.maxFiles {
            oversizedEntries.append(MirageSyncFileEntry(
                index: idx,
                path: "\(longDir)f_\(idx).bin",
                size: 1,
                sha256: zeroHash
            ))
        }
        let oversizedOffer = MirageSyncTransferOffer(
            transferID: UUID().uuidString,
            wallpaperID: "",
            sourceKind: MirageSyncProtocol.SourceKind.local.rawValue,
            title: "Oversized",
            type: "scene",
            contentRating: "Everyone",
            description: String(repeating: "x", count: 9 * 1024 * 1024),
            baked: false,
            dependencyID: "",
            totalBytes: UInt64(projectPayload.count) + UInt64(MirageSyncProtocol.maxFiles - 1),
            files: oversizedEntries
        )
        var oversizedRejected = false
        do {
            try MirageSyncProtocol.validateOffer(oversizedOffer)
        } catch MirageSyncError.invalidManifest {
            oversizedRejected = true
        }
        precondition(oversizedRejected)

        // Transmit the valid >1.1 MiB 10,000-file offer over encrypted loopback transport & reply with 10k resume plan.
        let listener = try createLoopbackListener()
        defer { Darwin.close(listener.fd) }
        let key1 = MirageSyncCrypto.randomBytes(32)
        let key2 = MirageSyncCrypto.randomBytes(32)
        let serverDone = DispatchSemaphore(value: 0)
        let receivedCount = LockedBox<Int>(0)
        DispatchQueue.global().async {
            defer { serverDone.signal() }
            var addr = sockaddr_in()
            var len = socklen_t(MemoryLayout<sockaddr_in>.size)
            let conn = withUnsafeMutablePointer(to: &addr) { ptr in
                ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    Darwin.accept(listener.fd, $0, &len)
                }
            }
            guard conn >= 0 else { return }
            let transport = MirageSyncTransport(socket: conn)
            defer { transport.close() }
            do {
                try transport.enableEncryption(sendKey: key2, recvKey: key1)
                let frame = try transport.readFrame(idleTimeout: 10)
                let parsed = try MirageSyncTransferOffer(dictionary: try frame.jsonDictionary())
                receivedCount.set(parsed.files.count)
                let fullResume = (0..<parsed.files.count).map {
                    MirageSyncResumePlan(index: $0, offset: 0, skip: true)
                }
                let accept = MirageSyncTransferAccept(
                    transferID: parsed.transferID,
                    accepted: true,
                    reason: "",
                    conflictPolicy: .replace,
                    resume: fullResume
                )
                try transport.writeJSON(type: .transferAccept, object: accept.dictionaryRepresentation, idleTimeout: 10)
            } catch {}
        }

        let cliFD = try dialLoopbackRaw(port: listener.port)
        let cliTransport = MirageSyncTransport(socket: cliFD)
        defer { cliTransport.close() }
        try cliTransport.enableEncryption(sendKey: key1, recvKey: key2)
        try cliTransport.writeFrame(type: .transferOffer, plaintext: encoded, idleTimeout: 10)
        let acceptFrame = try cliTransport.readFrameExpecting(.transferAccept, idleTimeout: 10)
        let accept = try MirageSyncTransferAccept(dictionary: try acceptFrame.jsonDictionary())
        serverDone.wait()
        precondition(
            receivedCount.get() == MirageSyncProtocol.maxFiles
                && accept.accepted
                && accept.transferID == hugeOffer.transferID
                && accept.resume.count == MirageSyncProtocol.maxFiles
        )
    }

    private static func verifyTimeoutsAndActiveCancellation() throws {
        let root = FileManager.default.temporaryDirectory
            .appending(path: "MirageSyncTimeout-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let sourceDir = root.appending(path: "src", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: sourceDir, withIntermediateDirectories: true)
        try Data("{\"title\":\"Timeout\",\"type\":\"video\",\"file\":\"v.mp4\"}".utf8)
            .write(to: sourceDir.appending(path: "project.json"))
        try MirageSyncCrypto.randomBytes(64_000).write(to: sourceDir.appending(path: "v.mp4"))
        let offer = try MirageSyncManifestBuilder.build(directory: sourceDir)

        let c2s = MirageSyncCrypto.randomBytes(32)
        let s2c = MirageSyncCrypto.randomBytes(32)
        let idA = makeIdentity(id: "TO-CLI", name: "Cli", platform: "macos")
        let idB = makeIdentity(id: "TO-SRV", name: "Srv", platform: "android")
        let peerB = MirageSyncPeerInfo(
            deviceID: idB.deviceID,
            deviceName: idB.deviceName,
            platform: idB.platform,
            appVersion: "1.0",
            capabilities: idB.capabilityWireStrings,
            fingerprintHex: idB.fingerprintHex
        )

        func openEncryptedPair() throws -> (client: MirageSyncSession, serverTransport: MirageSyncTransport) {
            let listener = try createLoopbackListener()
            defer { Darwin.close(listener.fd) }
            let acceptedSem = DispatchSemaphore(value: 0)
            let serverTransportBox = LockedBox<MirageSyncTransport?>(nil)
            DispatchQueue.global().async {
                defer { acceptedSem.signal() }
                var addr = sockaddr_in()
                var len = socklen_t(MemoryLayout<sockaddr_in>.size)
                let fd = withUnsafeMutablePointer(to: &addr) { ptr in
                    ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                        Darwin.accept(listener.fd, $0, &len)
                    }
                }
                if fd >= 0 {
                    let t = MirageSyncTransport(socket: fd)
                    try? t.enableEncryption(sendKey: s2c, recvKey: c2s)
                    serverTransportBox.set(t)
                }
            }
            let cfd = try dialLoopbackRaw(port: listener.port)
            let ct = MirageSyncTransport(socket: cfd)
            try ct.enableEncryption(sendKey: c2s, recvKey: s2c)
            let session = MirageSyncSession(
                socket: cfd,
                transport: ct,
                localIdentity: idA,
                remotePeer: peerB,
                safetyCode: "123456",
                initiatedByLocal: true
            )
            acceptedSem.wait()
            return (session, serverTransportBox.get()!)
        }

        // 1. Stalled TRANSFER_ACCEPT interrupted via isCancelled flag WITHOUT closing socket first.
        do {
            let (session, serverTransport) = try openEncryptedPair()
            defer {
                session.close()
                serverTransport.close()
            }
            let peerDone = DispatchSemaphore(value: 0)
            DispatchQueue.global().async {
                defer { peerDone.signal() }
                _ = try? serverTransport.readFrame(idleTimeout: 5) // reads offer, then stalls
                Thread.sleep(forTimeInterval: 0.6)
            }
            let cancelFlag = LockedFlag()
            DispatchQueue.global().asyncAfter(deadline: .now() + 0.15) {
                cancelFlag.set(true)
            }
            let start = ProcessInfo.processInfo.systemUptime
            var cancelled = false
            do {
                _ = try MirageSyncTransferEngine.sendDirectory(
                    session: session,
                    directory: sourceDir,
                    offer: offer,
                    timeouts: MirageSyncTransferEngine.Timeouts(
                        controlAccept: 10,
                        controlResult: 10,
                        streamIdle: 10
                    ),
                    isCancelled: { cancelFlag.get() }
                )
            } catch MirageSyncError.cancelled {
                cancelled = true
            }
            let elapsed = ProcessInfo.processInfo.systemUptime - start
            peerDone.wait()
            precondition(cancelled && elapsed < 1.0)
        }

        // 2. Stalled TRANSFER_ACCEPT hits explicit controlAccept deadline.
        do {
            let (session, serverTransport) = try openEncryptedPair()
            defer {
                session.close()
                serverTransport.close()
            }
            let peerDone = DispatchSemaphore(value: 0)
            DispatchQueue.global().async {
                defer { peerDone.signal() }
                _ = try? serverTransport.readFrame(idleTimeout: 5)
                Thread.sleep(forTimeInterval: 1.0)
            }
            let start = ProcessInfo.processInfo.systemUptime
            var timedOut = false
            do {
                _ = try MirageSyncTransferEngine.sendDirectory(
                    session: session,
                    directory: sourceDir,
                    offer: offer,
                    timeouts: MirageSyncTransferEngine.Timeouts(
                        controlAccept: 0.3,
                        controlResult: 0.3,
                        streamIdle: 0.3
                    )
                )
            } catch MirageSyncError.io {
                timedOut = true
            }
            let elapsed = ProcessInfo.processInfo.systemUptime - start
            peerDone.wait()
            precondition(timedOut && elapsed < 1.2)
        }

        // 3. Stalled TRANSFER_RESULT hits controlResult deadline.
        do {
            let (session, serverTransport) = try openEncryptedPair()
            defer {
                session.close()
                serverTransport.close()
            }
            let peerDone = DispatchSemaphore(value: 0)
            DispatchQueue.global().async {
                defer { peerDone.signal() }
                guard let offerFrame = try? serverTransport.readFrame(idleTimeout: 5),
                      let parsedOffer = try? MirageSyncTransferOffer(dictionary: try offerFrame.jsonDictionary()) else {
                    return
                }
                let accept = MirageSyncTransferAccept(
                    transferID: parsedOffer.transferID,
                    accepted: true,
                    reason: "",
                    conflictPolicy: .replace,
                    resume: []
                )
                try? serverTransport.writeJSON(
                    type: .transferAccept,
                    object: accept.dictionaryRepresentation,
                    idleTimeout: 5
                )
                while let frame = try? serverTransport.readFrame(idleTimeout: 5) {
                    if frame.type == .transferCommit { break }
                }
                Thread.sleep(forTimeInterval: 1.0)
            }
            let start = ProcessInfo.processInfo.systemUptime
            var timedOut = false
            do {
                _ = try MirageSyncTransferEngine.sendDirectory(
                    session: session,
                    directory: sourceDir,
                    offer: offer,
                    timeouts: MirageSyncTransferEngine.Timeouts(
                        controlAccept: 5,
                        controlResult: 0.3,
                        streamIdle: 5
                    )
                )
            } catch MirageSyncError.io {
                timedOut = true
            }
            let elapsed = ProcessInfo.processInfo.systemUptime - start
            peerDone.wait()
            precondition(timedOut && elapsed < 1.5)
        }

        // 4. Active session.cancel() interrupts a blocked readFrame immediately via self-pipe.
        do {
            let (session, serverTransport) = try openEncryptedPair()
            defer {
                session.close()
                serverTransport.close()
            }
            DispatchQueue.global().asyncAfter(deadline: .now() + 0.1) {
                session.cancel()
            }
            let start = ProcessInfo.processInfo.systemUptime
            var interrupted = false
            do {
                _ = try session.transport.readFrame(idleTimeout: 10)
            } catch MirageSyncError.cancelled {
                interrupted = true
            }
            let elapsed = ProcessInfo.processInfo.systemUptime - start
            precondition(interrupted && elapsed < 0.5)
        }

        // 5. Receiver aborts stalled file stream on streamIdle timeout and notifies didAbortTransferID.
        do {
            let serverTrust = MirageSyncFileTrustStore(fileURL: root.appending(path: "st.json"))
            let clientTrust = MirageSyncFileTrustStore(fileURL: root.appending(path: "ct.json"))
            let gate = MirageSyncPairingGate()
            let workshopDir = root.appending(path: "ws", directoryHint: .isDirectory)
            let importedDir = root.appending(path: "imp", directoryHint: .isDirectory)
            let stagingDir = root.appending(path: "stg", directoryHint: .isDirectory)
            let handler = TestReceiveHandler(
                workshopDir: workshopDir,
                importedDir: importedDir,
                stagingDir: stagingDir
            )
            let server = MirageSyncServer(
                identity: idB,
                trustStore: serverTrust,
                pairingGate: gate,
                stagingRoot: stagingDir,
                delegate: handler,
                sessionIdleTimeout: 5,
                transferTimeouts: MirageSyncTransferEngine.Timeouts(
                    controlAccept: 1,
                    controlResult: 1,
                    streamIdle: 0.3
                )
            )
            try server.start(port: 0, loopbackOnly: true)
            defer { server.stop() }

            let pin = gate.openPINWindow()
            _ = try MirageSyncClient.connect(
                host: "127.0.0.1",
                port: server.boundPort,
                local: idA,
                auth: .pin(pin),
                trustStore: clientTrust
            ).close()

            let cli = try MirageSyncClient.connect(
                host: "127.0.0.1",
                port: server.boundPort,
                local: idA,
                auth: .trusted(expectedServerDeviceID: idB.deviceID),
                trustStore: clientTrust
            )
            defer { cli.close() }

            try cli.transport.writeFrame(
                type: .transferOffer,
                plaintext: try MirageSyncProtocol.encodeOffer(offer),
                idleTimeout: 5
            )
            _ = try cli.transport.readFrameExpecting(.transferAccept, idleTimeout: 5)
            // Stall without sending FILE_HEADER/FILE_CHUNK; receiver must abort on streamIdle (0.3s).
            for _ in 0..<40 {
                if handler.abortedTransferIDs.contains(offer.transferID) { break }
                Thread.sleep(forTimeInterval: 0.05)
            }
            precondition(handler.abortedTransferIDs.contains(offer.transferID))
        }
    }

    private static func verifyRound2SecurityAndConcurrency() throws {
        let root = FileManager.default.temporaryDirectory
            .appending(path: "MirageSyncR2-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        // 1. Constant-time SPAKE2 infinity helper selects fallbackRandomK branchlessly on pA == w*M.
        do {
            let w = try MirageSyncSPAKE2.derivePasswordScalar(pin: "135790")
            let y = MirageSyncSPAKE2.randomNonZeroScalar()
            let zero = MirageSyncSPAKE2.Scalar.fromBigEndian32(Data(repeating: 0, count: 32))!
            let pAInf = MirageSyncSPAKE2.makeClientShare(x: zero, w: w)
            let fallback = MirageSyncCrypto.randomBytes(65)
            let infRes = try MirageSyncSPAKE2.computeServerSharedPointConstantTime(
                y: y, w: w, peerShareA: pAInf, fallbackRandomK: fallback
            )
            precondition(infRes.isInvalidShare && infRes.sharedK == fallback)

            let x = MirageSyncSPAKE2.randomNonZeroScalar()
            let pAValid = MirageSyncSPAKE2.makeClientShare(x: x, w: w)
            let validRes = try MirageSyncSPAKE2.computeServerSharedPointConstantTime(
                y: y, w: w, peerShareA: pAValid, fallbackRandomK: fallback
            )
            let expectedK = try MirageSyncSPAKE2.computeServerSharedPoint(y: y, w: w, peerShareA: pAValid)!
            precondition(!validRes.isInvalidShare && validRes.sharedK == expectedK)
        }

        // 2a. 200 disconnect probes after SERVER_HELLO MUST NOT exceed 5 SERVER_HELLO(ok) & lock out.
        let serverId = makeIdentity(id: "R2-SRV", name: "R2Srv", platform: "macos")
        let clientId = makeIdentity(id: "R2-CLI", name: "R2Cli", platform: "android")
        do {
            let trust = MirageSyncFileTrustStore(fileURL: root.appending(path: "probe-trust.json"))
            let gate = MirageSyncPairingGate()
            let handler = TestReceiveHandler(
                workshopDir: root.appending(path: "ws1"),
                importedDir: root.appending(path: "imp1"),
                stagingDir: root.appending(path: "stg1")
            )
            let server = MirageSyncServer(
                identity: serverId,
                trustStore: trust,
                pairingGate: gate,
                stagingRoot: root.appending(path: "stg1"),
                delegate: handler
            )
            try server.start(port: 0, loopbackOnly: true)
            defer { server.stop() }
            let port = server.boundPort
            _ = gate.openPINWindow()

            let dummyW = try MirageSyncSPAKE2.derivePasswordScalar(pin: "000000")
            var okCount = 0
            for _ in 0..<200 {
                do {
                    let fd = try dialLoopbackRaw(port: port)
                    let tr = MirageSyncTransport(socket: fd)
                    defer { tr.close() }
                    try tr.exchangeMagic(idleTimeout: 5)
                    let x = MirageSyncSPAKE2.randomNonZeroScalar()
                    let pA = MirageSyncSPAKE2.makeClientShare(x: x, w: dummyW)
                    let rawCH = try JSONSerialization.data(withJSONObject: [
                        "version": MirageSyncProtocol.version,
                        "kex": MirageSyncProtocol.KeyExchangeMode.spake2P256.rawValue,
                        "pakePub": pA.base64EncodedString(),
                        "clientNonce": MirageSyncCrypto.randomBytes(32).base64EncodedString(),
                    ])
                    try tr.writePlainFrame(type: .clientHello, payload: rawCH, idleTimeout: 5)
                    let sh = try tr.readPlainFrame(maximum: MirageSyncProtocol.maxHandshakeFrame, idleTimeout: 5)
                    let shDict = try sh.jsonDictionary()
                    if MirageSyncProtocol.nonNullString(shDict["status"]) == MirageSyncProtocol.AuthStatus.ok.rawValue {
                        okCount += 1
                    }
                } catch {}
            }
            precondition(okCount == 5 && !gate.isPINOpen() && gate.isIPLockedOut("127.0.0.1"))
        }

        // 2b. 4 disconnect probes + 5th attempt with real PIN still succeeds AND clears IP lockout.
        do {
            let srvTrust = MirageSyncFileTrustStore(fileURL: root.appending(path: "att5-st.json"))
            let cliTrust = MirageSyncFileTrustStore(fileURL: root.appending(path: "att5-ct.json"))
            let gate = MirageSyncPairingGate()
            let handler = TestReceiveHandler(
                workshopDir: root.appending(path: "ws2"),
                importedDir: root.appending(path: "imp2"),
                stagingDir: root.appending(path: "stg2")
            )
            let server = MirageSyncServer(
                identity: serverId,
                trustStore: srvTrust,
                pairingGate: gate,
                stagingRoot: root.appending(path: "stg2"),
                delegate: handler
            )
            try server.start(port: 0, loopbackOnly: true)
            defer { server.stop() }
            let pin = gate.openPINWindow()
            let dummyW = try MirageSyncSPAKE2.derivePasswordScalar(pin: "000000")
            for _ in 0..<4 {
                let fd = try dialLoopbackRaw(port: server.boundPort)
                let tr = MirageSyncTransport(socket: fd)
                defer { tr.close() }
                try tr.exchangeMagic(idleTimeout: 5)
                let rawCH = try JSONSerialization.data(withJSONObject: [
                    "version": MirageSyncProtocol.version,
                    "kex": MirageSyncProtocol.KeyExchangeMode.spake2P256.rawValue,
                    "pakePub": MirageSyncSPAKE2.makeClientShare(x: MirageSyncSPAKE2.randomNonZeroScalar(), w: dummyW)
                        .base64EncodedString(),
                    "clientNonce": MirageSyncCrypto.randomBytes(32).base64EncodedString(),
                ])
                try tr.writePlainFrame(type: .clientHello, payload: rawCH, idleTimeout: 5)
                _ = try tr.readPlainFrame(maximum: MirageSyncProtocol.maxHandshakeFrame, idleTimeout: 5)
            }
            let s5 = try MirageSyncClient.connect(
                host: "127.0.0.1",
                port: server.boundPort,
                local: clientId,
                auth: .pin(pin),
                trustStore: cliTrust
            )
            s5.close()
            precondition(!gate.isIPLockedOut("127.0.0.1"))
            let sTrusted = try MirageSyncClient.connect(
                host: "127.0.0.1",
                port: server.boundPort,
                local: clientId,
                auth: .trusted(expectedServerDeviceID: serverId.deviceID),
                trustStore: cliTrust
            )
            precondition(sTrusted.remotePeer.maxOfferFrame == MirageSyncProtocol.maxOfferFrame)
            sTrusted.close()
        }

        // 2c. 5 disconnects across 5 distinct IPs exhaust PIN window immediately.
        do {
            let gate = MirageSyncPairingGate()
            _ = gate.openPINWindow()
            for idx in 1...5 {
                let res = gate.beginSPAKE2PIN(remoteIP: "10.0.0.\(idx)")
                guard case .ready(_, _, let attemptID) = res else {
                    preconditionFailure("Expected ready on IP \(idx)")
                }
                gate.abandonSPAKE2Attempt(attemptID: attemptID)
            }
            precondition(!gate.isPINOpen())
            guard case .pinRequired = gate.beginSPAKE2PIN(remoteIP: "10.0.0.6") else {
                preconditionFailure("Expected pinRequired on 6th distinct IP")
            }
        }

        // 3. Trusted reconnect revocation race MUST NOT resurrect deleted trust on server or client.
        final class HookedTrustStore: MirageSyncTrustStoreProtocol, @unchecked Sendable {
            private let inner: MirageSyncFileTrustStore
            var beforeUpdateIfTrusted: (() -> Void)?

            init(_ inner: MirageSyncFileTrustStore) {
                self.inner = inner
            }

            func find(deviceID: String) -> MirageSyncTrustedPeer? { inner.find(deviceID: deviceID) }
            func save(_ peer: MirageSyncTrustedPeer) throws { try inner.save(peer) }
            func remove(deviceID: String) throws { try inner.remove(deviceID: deviceID) }
            func list() -> [MirageSyncTrustedPeer] { inner.list() }
            func findWithGeneration(deviceID: String) -> (peer: MirageSyncTrustedPeer, generation: UInt64)? {
                inner.findWithGeneration(deviceID: deviceID)
            }
            @discardableResult
            func saveTrustedPeer(_ peer: MirageSyncTrustedPeer) throws -> UInt64 {
                try inner.saveTrustedPeer(peer)
            }
            func updateIfTrusted(
                _ peer: MirageSyncTrustedPeer,
                expectedFingerprintHex: String,
                expectedGeneration: UInt64
            ) throws -> Bool {
                beforeUpdateIfTrusted?()
                return try inner.updateIfTrusted(
                    peer,
                    expectedFingerprintHex: expectedFingerprintHex,
                    expectedGeneration: expectedGeneration
                )
            }
            func isTrusted(deviceID: String, fingerprintHex: String, generation: UInt64) -> Bool {
                inner.isTrusted(deviceID: deviceID, fingerprintHex: fingerprintHex, generation: generation)
            }
        }

        do {
            let srvFile = MirageSyncFileTrustStore(fileURL: root.appending(path: "race-st.json"))
            let cliFile = MirageSyncFileTrustStore(fileURL: root.appending(path: "race-ct.json"))
            let srvHook = HookedTrustStore(srvFile)
            let cliHook = HookedTrustStore(cliFile)
            let gate = MirageSyncPairingGate()
            let handler = TestReceiveHandler(
                workshopDir: root.appending(path: "ws3"),
                importedDir: root.appending(path: "imp3"),
                stagingDir: root.appending(path: "stg3")
            )
            let server = MirageSyncServer(
                identity: serverId,
                trustStore: srvHook,
                pairingGate: gate,
                stagingRoot: root.appending(path: "stg3"),
                delegate: handler
            )
            try server.start(port: 0, loopbackOnly: true)
            defer { server.stop() }

            let pin1 = gate.openPINWindow()
            try MirageSyncClient.connect(
                host: "127.0.0.1",
                port: server.boundPort,
                local: clientId,
                auth: .pin(pin1),
                trustStore: cliHook
            ).close()

            // Server race: remove + disconnect fires between findWithGeneration and updateIfTrusted
            // with changed metadata (port/name) so a non-atomic save() WOULD have resurrected it!
            let idBumpedName = MirageSyncLocalIdentity(
                deviceID: clientId.deviceID,
                deviceName: "R2Cli-Renamed",
                platform: clientId.platform,
                appVersion: "2.0",
                capabilities: clientId.capabilities,
                signingKey: clientId.signingKey
            )
            srvHook.beforeUpdateIfTrusted = {
                try? srvFile.remove(deviceID: clientId.deviceID)
                server.disconnectPeer(deviceID: clientId.deviceID)
            }
            var serverRaceRejected = false
            do {
                _ = try MirageSyncClient.connect(
                    host: "127.0.0.1",
                    port: server.boundPort,
                    local: idBumpedName,
                    auth: .trusted(expectedServerDeviceID: serverId.deviceID),
                    trustStore: cliHook
                )
            } catch MirageSyncError.authRejected(let status, _) {
                serverRaceRejected = (status == MirageSyncProtocol.AuthStatus.pinRequired.rawValue)
            }
            srvHook.beforeUpdateIfTrusted = nil
            precondition(serverRaceRejected && srvFile.find(deviceID: clientId.deviceID) == nil)

            // Also verify remove + re-pair with identical identity key invalidates older generation!
            let pin2 = gate.openPINWindow()
            try MirageSyncClient.connect(
                host: "127.0.0.1",
                port: server.boundPort,
                local: clientId,
                auth: .pin(pin2),
                trustStore: cliHook
            ).close()
            let sessionGen1 = try MirageSyncClient.connect(
                host: "127.0.0.1",
                port: server.boundPort,
                local: clientId,
                auth: .trusted(expectedServerDeviceID: serverId.deviceID),
                trustStore: cliHook
            )
            defer { sessionGen1.close() }
            let gen1OnServer = srvFile.findWithGeneration(deviceID: clientId.deviceID)!.generation
            try srvFile.remove(deviceID: clientId.deviceID)
            let pin3 = gate.openPINWindow()
            try MirageSyncClient.connect(
                host: "127.0.0.1",
                port: server.boundPort,
                local: clientId,
                auth: .pin(pin3),
                trustStore: cliHook
            ).close()
            let gen2OnServer = srvFile.findWithGeneration(deviceID: clientId.deviceID)!.generation
            precondition(gen2OnServer != gen1OnServer)
            precondition(!srvFile.isTrusted(
                deviceID: clientId.deviceID,
                fingerprintHex: clientId.fingerprintHex,
                generation: gen1OnServer
            ))
            let genCheckDir = root.appending(path: "gen-check", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: genCheckDir, withIntermediateDirectories: true)
            try Data("{\"title\":\"Gen\",\"type\":\"video\",\"file\":\"v.mp4\"}".utf8)
                .write(to: genCheckDir.appending(path: "project.json"))
            try Data("abc".utf8).write(to: genCheckDir.appending(path: "v.mp4"))
            let genOffer = try MirageSyncManifestBuilder.build(directory: genCheckDir)
            var staleGenRejected = false
            do {
                _ = try MirageSyncTransferEngine.sendDirectory(
                    session: sessionGen1,
                    directory: genCheckDir,
                    offer: genOffer
                )
            } catch {
                staleGenRejected = true
            }
            precondition(staleGenRejected)

            // Client race: remove server from client trust store mid-reconnect
            cliHook.beforeUpdateIfTrusted = {
                try? cliFile.remove(deviceID: serverId.deviceID)
            }
            var clientRaceRejected = false
            do {
                _ = try MirageSyncClient.connect(
                    host: "127.0.0.1",
                    port: server.boundPort,
                    local: clientId,
                    auth: .trusted(expectedServerDeviceID: serverId.deviceID),
                    trustStore: cliHook
                )
            } catch MirageSyncError.authRejected(let status, _) {
                clientRaceRejected = (status == MirageSyncProtocol.AuthStatus.pinRequired.rawValue)
            }
            cliHook.beforeUpdateIfTrusted = nil
            precondition(clientRaceRejected && cliFile.find(deviceID: serverId.deviceID) == nil)
        }

        // 4. Concurrent same-transferID mutual exclusion on sender ResumeStore & receiver TransferEngine.
        do {
            let resumeStore = MirageSyncResumeStore(fileURL: root.appending(path: "concurrent-resume.json"))
            let r1 = resumeStore.acquireTransferID(peerID: "P1", sourceKey: "W1", manifestFingerprint: "FP1")
            guard case .acquired(let tid1) = r1 else { preconditionFailure("Expected first acquire") }
            let r2 = resumeStore.acquireTransferID(peerID: "P1", sourceKey: "W1", manifestFingerprint: "FP1")
            precondition(r2 == .alreadyInFlight(tid1))

            resumeStore.releaseTransferID(tid1, outcome: .keepForResume)
            let r3 = resumeStore.acquireTransferID(peerID: "P1", sourceKey: "W1", manifestFingerprint: "FP1")
            precondition(r3 == .acquired(tid1))

            resumeStore.releaseTransferID(tid1, outcome: .completed)
            let r4 = resumeStore.acquireTransferID(peerID: "P1", sourceKey: "W1", manifestFingerprint: "FP1")
            guard case .acquired(let tid2) = r4, tid2 != tid1 else {
                preconditionFailure("Expected fresh transferID after completion")
            }
            resumeStore.releaseTransferID(tid2, outcome: .aborted)

            // Receiver concurrent duplicate transferID test over two real loopback connections
            let srvTrust = MirageSyncFileTrustStore(fileURL: root.appending(path: "busy-st.json"))
            let cliTrust = MirageSyncFileTrustStore(fileURL: root.appending(path: "busy-ct.json"))
            let gate = MirageSyncPairingGate()
            let srcDir = root.appending(path: "busy-src", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: srcDir, withIntermediateDirectories: true)
            try Data("{\"title\":\"BusyTest\",\"type\":\"video\",\"file\":\"v.mp4\"}".utf8)
                .write(to: srcDir.appending(path: "project.json"))
            try MirageSyncCrypto.randomBytes(120_000).write(to: srcDir.appending(path: "v.mp4"))
            let fixedID = UUID().uuidString
            let offer = try MirageSyncManifestBuilder.build(directory: srcDir).withTransferID(fixedID)

            let workshopDir = root.appending(path: "ws4", directoryHint: .isDirectory)
            let importedDir = root.appending(path: "imp4", directoryHint: .isDirectory)
            let stagingDir = root.appending(path: "stg4", directoryHint: .isDirectory)
            let handler = TestReceiveHandler(
                workshopDir: workshopDir,
                importedDir: importedDir,
                stagingDir: stagingDir
            )
            let firstStarted = DispatchSemaphore(value: 0)
            let offerCallbacks = LockedBox<Int>(0)
            let server = MirageSyncServer(
                identity: serverId,
                trustStore: srvTrust,
                pairingGate: gate,
                stagingRoot: stagingDir,
                delegate: handler
            )
            try server.start(port: 0, loopbackOnly: true)
            defer { server.stop() }

            let pin = gate.openPINWindow()
            try MirageSyncClient.connect(
                host: "127.0.0.1",
                port: server.boundPort,
                local: clientId,
                auth: .pin(pin),
                trustStore: cliTrust
            ).close()

            handler.onOfferReceived = { _ in
                offerCallbacks.set(offerCallbacks.get() + 1)
                firstStarted.signal()
            }
            defer { handler.onOfferReceived = nil }

            let s1 = try MirageSyncClient.connect(
                host: "127.0.0.1",
                port: server.boundPort,
                local: clientId,
                auth: .trusted(expectedServerDeviceID: serverId.deviceID),
                trustStore: cliTrust
            )
            defer { s1.close() }
            let s2 = try MirageSyncClient.connect(
                host: "127.0.0.1",
                port: server.boundPort,
                local: clientId,
                auth: .trusted(expectedServerDeviceID: serverId.deviceID),
                trustStore: cliTrust
            )
            defer { s2.close() }

            // Start transfer #1 manually so it sits active in receiveTransfer mid-stream.
            let encOffer = try MirageSyncProtocol.encodeOffer(offer)
            try s1.transport.writeFrame(type: .transferOffer, plaintext: encOffer, idleTimeout: 5)
            let acc1Frame = try s1.transport.readFrameExpecting(.transferAccept, idleTimeout: 5)
            let acc1 = try MirageSyncTransferAccept(dictionary: try acc1Frame.jsonDictionary())
            precondition(acc1.accepted && firstStarted.wait(timeout: .now() + 5) == .success)

            // Start concurrent transfer #2 with identical transferID: must fail immediately with ERR_BUSY
            // WITHOUT invoking delegate.onOfferReceived again or deleting s1's staging!
            var secondGotBusy = false
            do {
                _ = try MirageSyncTransferEngine.sendDirectory(
                    session: s2,
                    directory: srcDir,
                    offer: offer
                )
            } catch MirageSyncError.transferFailed(let code, _) {
                secondGotBusy = (code == MirageSyncProtocol.ErrorCode.busy.rawValue)
            }
            precondition(secondGotBusy && offerCallbacks.get() == 1)
            precondition(FileManager.default.fileExists(
                atPath: MirageSyncTransferEngine.stagingDirectory(in: stagingDir, forTransferID: fixedID).path
            ))

            // Complete transfer #1 across the wire -> must succeed and ingest cleanly!
            for entry in offer.files {
                let data = try Data(contentsOf: srcDir.appending(path: entry.path))
                try s1.transport.writeJSON(type: .fileHeader, object: [
                    "transferId": offer.transferID,
                    "index": entry.index,
                    "offset": 0,
                    "length": data.count,
                ], idleTimeout: 5)
                if !data.isEmpty {
                    try s1.transport.writeFileChunk(fileIndex: entry.index, offset: 0, data: data, idleTimeout: 5)
                }
            }
            try s1.transport.writeJSON(type: .transferCommit, object: ["transferId": offer.transferID], idleTimeout: 5)
            let res1Frame = try s1.transport.readFrameExpecting(.transferResult, idleTimeout: 5)
            let res1 = try MirageSyncTransferResult(dictionary: try res1Frame.jsonDictionary())
            precondition(res1.ok && !res1.savedID.isEmpty)
        }

        // 5. Negotiated maxOfferFrame cap + v1 CLIENT_HELLO -> SERVER_HELLO version_mismatch.
        do {
            let dummyDir = root.appending(path: "neg-dir", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: dummyDir, withIntermediateDirectories: true)
            try Data("{\"title\":\"Neg\",\"type\":\"video\",\"file\":\"v.mp4\"}".utf8)
                .write(to: dummyDir.appending(path: "project.json"))
            var entries: [MirageSyncFileEntry] = []
            let pjHash = MirageSyncCrypto.hexEncode(
                MirageSyncCrypto.sha256(Data("{\"title\":\"Neg\",\"type\":\"video\",\"file\":\"v.mp4\"}".utf8))
            )
            entries.append(MirageSyncFileEntry(index: 0, path: "project.json", size: 46, sha256: pjHash))
            let zHash = String(repeating: "a", count: 64)
            for idx in 1..<MirageSyncProtocol.maxFiles {
                entries.append(MirageSyncFileEntry(index: idx, path: "a/b/\(idx).bin", size: 1, sha256: zHash))
            }
            let largeOffer = MirageSyncTransferOffer(
                transferID: UUID().uuidString,
                wallpaperID: "",
                sourceKind: MirageSyncProtocol.SourceKind.local.rawValue,
                title: "Neg",
                type: "video",
                contentRating: "Everyone",
                description: "",
                baked: false,
                dependencyID: "",
                totalBytes: 46 + UInt64(MirageSyncProtocol.maxFiles - 1),
                files: entries
            )
            let encLen = try MirageSyncProtocol.encodeOffer(largeOffer).count
            precondition(encLen > MirageSyncProtocol.maxEncryptedFrame)

            let limitedPeer = MirageSyncPeerInfo(
                deviceID: serverId.deviceID,
                deviceName: serverId.deviceName,
                platform: serverId.platform,
                appVersion: "1.0",
                capabilities: serverId.capabilityWireStrings,
                fingerprintHex: serverId.fingerprintHex,
                maxOfferFrame: MirageSyncProtocol.maxEncryptedFrame
            )
            let listener = try createLoopbackListener()
            defer { Darwin.close(listener.fd) }
            let fd = try dialLoopbackRaw(port: listener.port)
            let tr = MirageSyncTransport(socket: fd)
            try tr.enableEncryption(
                sendKey: MirageSyncCrypto.randomBytes(32),
                recvKey: MirageSyncCrypto.randomBytes(32)
            )
            let limitedSession = MirageSyncSession(
                socket: fd,
                transport: tr,
                localIdentity: clientId,
                remotePeer: limitedPeer,
                safetyCode: "123456",
                initiatedByLocal: true
            )
            defer { limitedSession.close() }
            var limitRejected = false
            do {
                _ = try MirageSyncTransferEngine.sendDirectory(
                    session: limitedSession,
                    directory: dummyDir,
                    offer: largeOffer
                )
            } catch MirageSyncError.invalidManifest(let msg) {
                limitRejected = msg.contains("negotiated")
            }
            precondition(limitRejected)

            // v1 CLIENT_HELLO against v2 server -> clean SERVER_HELLO(version_mismatch)
            let srvTrust = MirageSyncFileTrustStore(fileURL: root.appending(path: "v1-st.json"))
            let gate = MirageSyncPairingGate()
            let handler = TestReceiveHandler(
                workshopDir: root.appending(path: "ws5"),
                importedDir: root.appending(path: "imp5"),
                stagingDir: root.appending(path: "stg5")
            )
            let server = MirageSyncServer(
                identity: serverId,
                trustStore: srvTrust,
                pairingGate: gate,
                stagingRoot: root.appending(path: "stg5"),
                delegate: handler
            )
            try server.start(port: 0, loopbackOnly: true)
            defer { server.stop() }
            let cliFD = try dialLoopbackRaw(port: server.boundPort)
            let cliTr = MirageSyncTransport(socket: cliFD)
            defer { cliTr.close() }
            try cliTr.exchangeMagic(idleTimeout: 5)
            let v1Hello = try JSONSerialization.data(withJSONObject: [
                "version": 1,
                "ephemeralPub": MirageSyncCrypto.generateEphemeralKey().publicKey.x963Representation.base64EncodedString(),
                "clientNonce": MirageSyncCrypto.randomBytes(32).base64EncodedString(),
            ])
            try cliTr.writePlainFrame(type: .clientHello, payload: v1Hello, idleTimeout: 5)
            let resp = try cliTr.readPlainFrame(maximum: MirageSyncProtocol.maxHandshakeFrame, idleTimeout: 5)
            let respDict = try resp.jsonDictionary()
            precondition(
                resp.type == .serverHello
                    && MirageSyncProtocol.int64Value(respDict["version"]) == Int64(MirageSyncProtocol.version)
                    && MirageSyncProtocol.nonNullString(respDict["status"])
                        == MirageSyncProtocol.AuthStatus.versionMismatch.rawValue
            )
        }
    }

    private static func verifyRound3CanonicalUUIDAndRevocationBoundary() throws {
        let root = FileManager.default.temporaryDirectory
            .appending(path: "mirage-sync-r3-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        // 1. MirageSyncResumeStore canonicalizes legacy uppercase records, deduplicates aliases,
        // and releases mixed-case transferIDs uniformly.
        do {
            let storeURL = root.appending(path: "resume-store.json")
            let rawUUID = "AAAAAAAA-BBBB-4CCC-8DDD-EEEEEEEEEEEE"
            let lowerUUID = MirageSyncProtocol.canonicalTransferID(rawUUID)
            precondition(lowerUUID == "aaaaaaaa-bbbb-4ccc-8ddd-eeeeeeeeeeee")
            let nowMs = Int64(Date().timeIntervalSince1970 * 1000)
            let legacyRecords = [
                MirageSyncResumeStore.Record(
                    peerID: "PEER-1",
                    sourceKey: "wp-1",
                    manifestFingerprint: "fp-1",
                    transferID: rawUUID,
                    updatedAtMs: nowMs - 5_000
                ),
                MirageSyncResumeStore.Record(
                    peerID: "PEER-1",
                    sourceKey: "wp-1",
                    manifestFingerprint: "fp-1",
                    transferID: lowerUUID,
                    updatedAtMs: nowMs
                ),
            ]
            try JSONEncoder().encode(legacyRecords).write(to: storeURL)
            let store = MirageSyncResumeStore(fileURL: storeURL)
            let loaded = store.allRecords()
            precondition(loaded.count == 1)
            precondition(loaded[0].transferID == lowerUUID)
            precondition(loaded[0].updatedAtMs == nowMs)

            let acq = store.acquireTransferID(
                peerID: "PEER-1",
                sourceKey: "wp-1",
                manifestFingerprint: "fp-1"
            )
            precondition(acq == .acquired(lowerUUID))
            let secondAcq = store.acquireTransferID(
                peerID: "PEER-1",
                sourceKey: "wp-1",
                manifestFingerprint: "fp-1"
            )
            precondition(secondAcq == .alreadyInFlight(lowerUUID))

            // Release using uppercase alias -> must clear both in-flight lock and record.
            store.markAborted(transferID: rawUUID)
            precondition(store.allRecords().isEmpty)

            let fresh = store.acquireTransferID(
                peerID: "PEER-2",
                sourceKey: "wp-2",
                manifestFingerprint: "fp-2"
            )
            if case .acquired(let generatedID) = fresh {
                precondition(generatedID == generatedID.lowercased())
                store.markCompleted(transferID: generatedID.uppercased())
                precondition(store.allRecords().isEmpty)
            } else {
                preconditionFailure("Expected newly generated canonical transfer ID")
            }
        }

        // 2. Concurrent uppercase/lowercase UUID alias on server:
        // Transfer 1 active with lowercase UUID; Transfer 2 with uppercase alias gets ERR_BUSY,
        // does NOT invoke onOffer or disturb staging, and Transfer 1 completes cleanly (and vice versa).
        do {
            for lowercaseFirst in [true, false] {
                let serverId = makeIdentity(id: "R3-BUSY-SRV", name: "BusySrv", platform: "macos")
                let clientId = makeIdentity(id: "R3-BUSY-CLI", name: "BusyCli", platform: "android")
                let srvTrust = MirageSyncFileTrustStore(fileURL: root.appending(path: "busy-st-\(lowercaseFirst).json"))
                let cliTrust = MirageSyncFileTrustStore(fileURL: root.appending(path: "busy-ct-\(lowercaseFirst).json"))
                let gate = MirageSyncPairingGate()
                let stagingDir = root.appending(path: "busy-stg-\(lowercaseFirst)", directoryHint: .isDirectory)
                let workshopDir = root.appending(path: "busy-ws-\(lowercaseFirst)", directoryHint: .isDirectory)
                let importedDir = root.appending(path: "busy-imp-\(lowercaseFirst)", directoryHint: .isDirectory)
                let handler = TestReceiveHandler(
                    workshopDir: workshopDir,
                    importedDir: importedDir,
                    stagingDir: stagingDir
                )
                let server = MirageSyncServer(
                    identity: serverId,
                    trustStore: srvTrust,
                    pairingGate: gate,
                    stagingRoot: stagingDir,
                    delegate: handler
                )
                try server.start(port: 0, loopbackOnly: true)
                defer { server.stop() }

                let pin = gate.openPINWindow()
                _ = try MirageSyncClient.connect(
                    host: "127.0.0.1",
                    port: server.boundPort,
                    local: clientId,
                    auth: .pin(pin),
                    trustStore: cliTrust
                ).close()

                let srcDir = root.appending(path: "busy-src-\(lowercaseFirst)", directoryHint: .isDirectory)
                try FileManager.default.createDirectory(at: srcDir, withIntermediateDirectories: true)
                try Data("{\"title\":\"CaseAlias\",\"type\":\"scene\",\"file\":\"scene.pkg\"}".utf8)
                    .write(to: srcDir.appending(path: "project.json"))
                let payload = MirageSyncCrypto.randomBytes(65_536)
                try payload.write(to: srcDir.appending(path: "scene.pkg"))

                let baseID = UUID().uuidString.lowercased()
                let firstID = lowercaseFirst ? baseID.lowercased() : baseID.uppercased()
                let secondID = lowercaseFirst ? baseID.uppercased() : baseID.lowercased()

                let built = try MirageSyncManifestBuilder.build(directory: srcDir)
                let firstOffer = built.withTransferID(firstID)
                let secondOffer = built.withTransferID(secondID)

                let offerCallbacks = LockedBox<Int>(0)
                let firstEntered = DispatchSemaphore(value: 0)
                handler.onOfferReceived = { _ in
                    var total = 0
                    let prev = offerCallbacks.get()
                    total = prev + 1
                    offerCallbacks.set(total)
                    firstEntered.signal()
                }

                let s1 = try MirageSyncClient.connect(
                    host: "127.0.0.1",
                    port: server.boundPort,
                    local: clientId,
                    auth: .trusted(expectedServerDeviceID: serverId.deviceID),
                    trustStore: cliTrust
                )
                defer { s1.close() }
                let s2 = try MirageSyncClient.connect(
                    host: "127.0.0.1",
                    port: server.boundPort,
                    local: clientId,
                    auth: .trusted(expectedServerDeviceID: serverId.deviceID),
                    trustStore: cliTrust
                )
                defer { s2.close() }

                try s1.transport.writeFrame(
                    type: .transferOffer,
                    plaintext: try MirageSyncProtocol.encodeOffer(firstOffer),
                    idleTimeout: 5
                )
                let acc1 = try MirageSyncTransferAccept(
                    dictionary: try s1.transport.readFrameExpecting(.transferAccept, idleTimeout: 5).jsonDictionary()
                )
                precondition(acc1.accepted && acc1.transferID == firstID)
                precondition(firstEntered.wait(timeout: .now() + 5) == .success)

                // Write a partial chunk into first transfer so staging dir has live in-progress data.
                let pkgEntry = firstOffer.files.first { $0.path == "scene.pkg" }!
                try s1.transport.writeJSON(type: .fileHeader, object: [
                    "transferId": firstID,
                    "index": pkgEntry.index,
                    "offset": 0,
                    "length": payload.count,
                ], idleTimeout: 5)
                try s1.transport.writeFileChunk(
                    fileIndex: pkgEntry.index,
                    offset: 0,
                    data: Data(payload.prefix(4096)),
                    idleTimeout: 5
                )

                var secondGotBusy = false
                do {
                    _ = try MirageSyncTransferEngine.sendDirectory(
                        session: s2,
                        directory: srcDir,
                        offer: secondOffer
                    )
                } catch MirageSyncError.transferFailed(let code, _) {
                    secondGotBusy = (code == MirageSyncProtocol.ErrorCode.busy.rawValue)
                }
                precondition(secondGotBusy && offerCallbacks.get() == 1)

                let canonicalStage = MirageSyncTransferEngine.stagingDirectory(in: stagingDir, forTransferID: firstID)
                precondition(FileManager.default.fileExists(atPath: canonicalStage.path))
                precondition(FileManager.default.fileExists(atPath: stagingDir.appending(path: "\(baseID).meta.json").path))

                // Finish transfer #1 -> must succeed with exact payload.
                try s1.transport.writeFileChunk(
                    fileIndex: pkgEntry.index,
                    offset: 4096,
                    data: Data(payload.dropFirst(4096)),
                    idleTimeout: 5
                )
                let pjEntry = firstOffer.files.first { $0.path == "project.json" }!
                let pjData = try Data(contentsOf: srcDir.appending(path: "project.json"))
                try s1.transport.writeJSON(type: .fileHeader, object: [
                    "transferId": firstID,
                    "index": pjEntry.index,
                    "offset": 0,
                    "length": pjData.count,
                ], idleTimeout: 5)
                try s1.transport.writeFileChunk(fileIndex: pjEntry.index, offset: 0, data: pjData, idleTimeout: 5)
                try s1.transport.writeJSON(type: .transferCommit, object: ["transferId": firstID], idleTimeout: 5)
                let res = try MirageSyncTransferResult(
                    dictionary: try s1.transport.readFrameExpecting(.transferResult, idleTimeout: 5).jsonDictionary()
                )
                precondition(res.ok && !res.savedID.isEmpty)
                let savedData = try Data(contentsOf: importedDir.appending(path: res.savedID).appending(path: "scene.pkg"))
                precondition(savedData == payload)
            }
        }

        // 3. Revocation & cancellation during verifyLoadable + synchronization boundary
        // Tests Workshop replacement (original untouched), same-key re-pair non-resurrection,
        // local import non-creation, and server disconnectPeer synchronization boundary.
        do {
            let serverId = makeIdentity(id: "R3-REV-SRV", name: "RevSrv", platform: "macos")
            let clientId = makeIdentity(id: "R3-REV-CLI", name: "RevCli", platform: "android")
            let srvTrust = MirageSyncFileTrustStore(fileURL: root.appending(path: "rev-st.json"))
            let cliTrust = MirageSyncFileTrustStore(fileURL: root.appending(path: "rev-ct.json"))
            let gate = MirageSyncPairingGate()
            let stagingDir = root.appending(path: "rev-stg", directoryHint: .isDirectory)
            let workshopDir = root.appending(path: "rev-ws", directoryHint: .isDirectory)
            let importedDir = root.appending(path: "rev-imp", directoryHint: .isDirectory)
            let handler = TestReceiveHandler(
                workshopDir: workshopDir,
                importedDir: importedDir,
                stagingDir: stagingDir
            )
            let server = MirageSyncServer(
                identity: serverId,
                trustStore: srvTrust,
                pairingGate: gate,
                stagingRoot: stagingDir,
                delegate: handler
            )
            try server.start(port: 0, loopbackOnly: true)
            defer { server.stop() }

            // 3a. Pre-populate Workshop item 987654321 with original-v1.
            let wsTarget = workshopDir.appending(path: "987654321", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: wsTarget, withIntermediateDirectories: true)
            try Data("{\"title\":\"OriginalV1\",\"type\":\"scene\",\"file\":\"scene.pkg\"}".utf8)
                .write(to: wsTarget.appending(path: "project.json"))
            let originalBytes = Data("original-workshop-v1".utf8)
            try originalBytes.write(to: wsTarget.appending(path: "scene.pkg"))

            let wsUpdateSrc = root.appending(path: "ws-update-src", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: wsUpdateSrc, withIntermediateDirectories: true)
            try Data("{\"title\":\"RevokedV2\",\"type\":\"scene\",\"file\":\"scene.pkg\"}".utf8)
                .write(to: wsUpdateSrc.appending(path: "project.json"))
            try Data("revoked-workshop-v2-payload".utf8).write(to: wsUpdateSrc.appending(path: "scene.pkg"))
            let wsOffer = try MirageSyncManifestBuilder.build(
                directory: wsUpdateSrc,
                metadata: MirageSyncManifestBuilder.Metadata(
                    transferID: UUID().uuidString.uppercased(),
                    wallpaperID: "987654321",
                    sourceKind: .workshop,
                    contentRating: "Everyone",
                    description: "",
                    baked: false,
                    dependencyID: "",
                    titleOverride: "RevokedV2"
                )
            )

            // Test revoke inside verifyLoadable (without immediate disconnect first so wire result arrives).
            let p1 = gate.openPINWindow()
            _ = try MirageSyncClient.connect(
                host: "127.0.0.1",
                port: server.boundPort,
                local: clientId,
                auth: .pin(p1),
                trustStore: cliTrust
            ).close()
            handler.onVerifyLoadable = { _, _ in
                try? srvTrust.remove(deviceID: clientId.deviceID)
            }
            let sRev1 = try MirageSyncClient.connect(
                host: "127.0.0.1",
                port: server.boundPort,
                local: clientId,
                auth: .trusted(expectedServerDeviceID: serverId.deviceID),
                trustStore: cliTrust
            )
            var gotAuthFailed1 = false
            do {
                _ = try MirageSyncTransferEngine.sendDirectory(
                    session: sRev1,
                    directory: wsUpdateSrc,
                    offer: wsOffer
                )
            } catch MirageSyncError.transferFailed(let code, _) {
                gotAuthFailed1 = (code == MirageSyncProtocol.ErrorCode.authFailed.rawValue)
            }
            sRev1.close()
            precondition(gotAuthFailed1)
            let actualWsBytes = try Data(contentsOf: wsTarget.appending(path: "scene.pkg"))
            precondition(actualWsBytes == originalBytes)
            let canonicalWsStage = MirageSyncTransferEngine.stagingDirectory(
                in: stagingDir,
                forTransferID: wsOffer.transferID
            )
            precondition(!FileManager.default.fileExists(atPath: canonicalWsStage.path))
            precondition(!FileManager.default.fileExists(
                atPath: stagingDir.appending(
                    path: "\(MirageSyncProtocol.canonicalTransferID(wsOffer.transferID)).meta.json"
                ).path
            ))

            // 3b. Same-key re-pair inside verifyLoadable (generation bumps) -> stale session still rejected!
            let p2 = gate.openPINWindow()
            _ = try MirageSyncClient.connect(
                host: "127.0.0.1",
                port: server.boundPort,
                local: clientId,
                auth: .pin(p2),
                trustStore: cliTrust
            ).close()
            let existingTrusted = srvTrust.find(deviceID: clientId.deviceID)!
            handler.onVerifyLoadable = { _, _ in
                try? srvTrust.remove(deviceID: clientId.deviceID)
                try? srvTrust.save(existingTrusted)
            }
            let wsOffer2 = wsOffer.withTransferID(UUID().uuidString)
            let sRev2 = try MirageSyncClient.connect(
                host: "127.0.0.1",
                port: server.boundPort,
                local: clientId,
                auth: .trusted(expectedServerDeviceID: serverId.deviceID),
                trustStore: cliTrust
            )
            var gotAuthFailed2 = false
            do {
                _ = try MirageSyncTransferEngine.sendDirectory(
                    session: sRev2,
                    directory: wsUpdateSrc,
                    offer: wsOffer2
                )
            } catch MirageSyncError.transferFailed(let code, _) {
                gotAuthFailed2 = (code == MirageSyncProtocol.ErrorCode.authFailed.rawValue)
            }
            sRev2.close()
            precondition(gotAuthFailed2)
            let actualWsBytes2 = try Data(contentsOf: wsTarget.appending(path: "scene.pkg"))
            precondition(actualWsBytes2 == originalBytes)
            precondition(!FileManager.default.fileExists(
                atPath: MirageSyncTransferEngine.stagingDirectory(in: stagingDir, forTransferID: wsOffer2.transferID).path
            ))

            // 3c. Local import + cross-thread removeTrustedPeer(remove + disconnectPeer) inside verifyLoadable.
            let localSrc = root.appending(path: "rev-local-src", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: localSrc, withIntermediateDirectories: true)
            try Data("{\"title\":\"RevokedLocal\",\"type\":\"video\",\"file\":\"v.mp4\"}".utf8)
                .write(to: localSrc.appending(path: "project.json"))
            try Data("local-revoked-video".utf8).write(to: localSrc.appending(path: "v.mp4"))
            let localOffer = try MirageSyncManifestBuilder.build(directory: localSrc)

            let verifyEntered = DispatchSemaphore(value: 0)
            let allowVerifyFinish = DispatchSemaphore(value: 0)
            let verifyExited = DispatchSemaphore(value: 0)
            handler.onVerifyLoadable = { _, _ in
                verifyEntered.signal()
                _ = allowVerifyFinish.wait(timeout: .now() + 10)
            }

            let sRev3 = try MirageSyncClient.connect(
                host: "127.0.0.1",
                port: server.boundPort,
                local: clientId,
                auth: .trusted(expectedServerDeviceID: serverId.deviceID),
                trustStore: cliTrust
            )
            let clientDone = DispatchSemaphore(value: 0)
            let clientFailed = LockedFlag()
            DispatchQueue.global().async {
                defer {
                    sRev3.close()
                    clientDone.signal()
                }
                do {
                    _ = try MirageSyncTransferEngine.sendDirectory(
                        session: sRev3,
                        directory: localSrc,
                        offer: localOffer
                    )
                } catch {
                    clientFailed.set(true)
                }
            }
            precondition(verifyEntered.wait(timeout: .now() + 10) == .success)
            // Revoke + disconnectPeer must complete promptly without deadlocking while verifyLoadable waits.
            try srvTrust.remove(deviceID: clientId.deviceID)
            server.disconnectPeer(deviceID: clientId.deviceID)
            allowVerifyFinish.signal()
            verifyExited.signal()
            precondition(clientDone.wait(timeout: .now() + 10) == .success)
            precondition(clientFailed.get())
            // Poll briefly for server-side receiveTransfer cleanup of stagedDir & sidecar after session close.
            let localCanonicalStage = MirageSyncTransferEngine.stagingDirectory(
                in: stagingDir,
                forTransferID: localOffer.transferID
            )
            let localSidecar = stagingDir.appending(
                path: "\(MirageSyncProtocol.canonicalTransferID(localOffer.transferID)).meta.json"
            )
            for _ in 0..<40 {
                if !FileManager.default.fileExists(atPath: localCanonicalStage.path)
                    && !FileManager.default.fileExists(atPath: localSidecar.path) {
                    break
                }
                Thread.sleep(forTimeInterval: 0.025)
            }
            precondition(!FileManager.default.fileExists(atPath: localCanonicalStage.path))
            precondition(!FileManager.default.fileExists(atPath: localSidecar.path))
            let importedEntries = (try? FileManager.default.contentsOfDirectory(atPath: importedDir.path)) ?? []
            precondition(importedEntries.isEmpty)

            // 3d. Cancellation during verifyLoadable (server.stop()) -> no imported entry created & staging cleaned.
            let p4 = gate.openPINWindow()
            _ = try MirageSyncClient.connect(
                host: "127.0.0.1",
                port: server.boundPort,
                local: clientId,
                auth: .pin(p4),
                trustStore: cliTrust
            ).close()
            let cancelOffer = localOffer.withTransferID(UUID().uuidString)
            let cancelEntered = DispatchSemaphore(value: 0)
            let allowCancelFinish = DispatchSemaphore(value: 0)
            handler.onVerifyLoadable = { _, _ in
                cancelEntered.signal()
                _ = allowCancelFinish.wait(timeout: .now() + 10)
            }
            let sCancel = try MirageSyncClient.connect(
                host: "127.0.0.1",
                port: server.boundPort,
                local: clientId,
                auth: .trusted(expectedServerDeviceID: serverId.deviceID),
                trustStore: cliTrust
            )
            let cancelClientDone = DispatchSemaphore(value: 0)
            let cancelFailed = LockedFlag()
            DispatchQueue.global().async {
                defer {
                    sCancel.close()
                    cancelClientDone.signal()
                }
                do {
                    _ = try MirageSyncTransferEngine.sendDirectory(
                        session: sCancel,
                        directory: localSrc,
                        offer: cancelOffer
                    )
                } catch {
                    cancelFailed.set(true)
                }
            }
            precondition(cancelEntered.wait(timeout: .now() + 10) == .success)
            server.stop()
            allowCancelFinish.signal()
            precondition(cancelClientDone.wait(timeout: .now() + 10) == .success)
            precondition(cancelFailed.get())
            let cancelStage = MirageSyncTransferEngine.stagingDirectory(
                in: stagingDir,
                forTransferID: cancelOffer.transferID
            )
            for _ in 0..<40 {
                if !FileManager.default.fileExists(atPath: cancelStage.path) { break }
                Thread.sleep(forTimeInterval: 0.025)
            }
            precondition(!FileManager.default.fileExists(atPath: cancelStage.path))
            let importedAfterCancel = (try? FileManager.default.contentsOfDirectory(atPath: importedDir.path)) ?? []
            precondition(importedAfterCancel.isEmpty)
        }
    }

    private static func verifyManualPairingReachablePeerRouting() throws {
        let root = FileManager.default.temporaryDirectory
            .appending(path: "mirage-sync-manual-peer-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let serverId = makeIdentity(id: "MANUAL-SRV-1", name: "ManualPhone", platform: "android")
        let clientId = makeIdentity(id: "MANUAL-CLI-1", name: "MacHost", platform: "macos")
        let srvTrust = MirageSyncFileTrustStore(fileURL: root.appending(path: "srv-trust.json"))
        let cliTrust = MirageSyncFileTrustStore(fileURL: root.appending(path: "cli-trust.json"))
        let gate = MirageSyncPairingGate()
        let stagingDir = root.appending(path: "stg", directoryHint: .isDirectory)
        let workshopDir = root.appending(path: "ws", directoryHint: .isDirectory)
        let importedDir = root.appending(path: "imp", directoryHint: .isDirectory)
        let handler = TestReceiveHandler(
            workshopDir: workshopDir,
            importedDir: importedDir,
            stagingDir: stagingDir
        )
        let server = MirageSyncServer(
            identity: serverId,
            trustStore: srvTrust,
            pairingGate: gate,
            stagingRoot: stagingDir,
            delegate: handler
        )
        try server.start(port: 0, loopbackOnly: true)
        let boundPort = server.boundPort
        var serverRunning = true
        defer {
            if serverRunning { server.stop() }
        }

        // 1. Pair via manual IP:port + PIN without any mDNS/Bonjour discoveredPeers.
        let pin = gate.openPINWindow()
        try MirageSyncClient.connect(
            host: "127.0.0.1",
            port: boundPort,
            local: clientId,
            auth: .pin(pin),
            trustStore: cliTrust
        ).close()

        let trusted = cliTrust.list()
        precondition(trusted.count == 1)
        precondition(trusted[0].deviceID == serverId.deviceID)
        precondition(trusted[0].lastHost == "127.0.0.1" && trusted[0].lastPort == boundPort)

        // Unverified saved peers do NOT appear in onlineTrustedPeers (keeps offline devices out of the menu).
        precondition(MirageSyncPeerFilter.onlineTrustedPeers(discovered: [], verifiedSaved: [], trusted: trusted).isEmpty)

        // Live authenticated probe verifies the manually paired saved endpoint is actually online.
        let probeOnline = MirageSyncClient.probeTrustedPeer(
            trusted[0],
            local: clientId,
            trustStore: cliTrust,
            connectTimeoutSeconds: 1.5,
            handshakeTimeoutSeconds: 2.0
        )
        guard case .reachable(let verifiedTarget) = probeOnline else {
            preconditionFailure("Expected manually paired server to probe reachable, got \(probeOnline)")
        }
        precondition(verifiedTarget.deviceID == serverId.deviceID)
        precondition(verifiedTarget.serviceName == "saved-\(serverId.deviceID)")
        precondition(verifiedTarget.host == "127.0.0.1" && verifiedTarget.port == boundPort)
        precondition(verifiedTarget.hasCapability(.rawScene))

        let onlineAfterProbe = MirageSyncPeerFilter.onlineTrustedPeers(
            discovered: [],
            verifiedSaved: [verifiedTarget],
            trusted: trusted
        )
        precondition(onlineAfterProbe.count == 1)
        let target = onlineAfterProbe[0]
        precondition(target.deviceID == serverId.deviceID)
        precondition(target.host == "127.0.0.1" && target.port == boundPort)

        // 2. Send a real wallpaper using the verified online saved endpoint.
        let srcDir = root.appending(path: "src-wp", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: srcDir, withIntermediateDirectories: true)
        try Data("{\"title\":\"ManualSend\",\"type\":\"scene\",\"file\":\"scene.pkg\"}".utf8)
            .write(to: srcDir.appending(path: "project.json"))
        let payload = Data("manual-saved-endpoint-payload".utf8)
        try payload.write(to: srcDir.appending(path: "scene.pkg"))
        let offer = try MirageSyncManifestBuilder.build(directory: srcDir)

        let sendSession = try MirageSyncClient.connect(
            host: target.host,
            port: target.port,
            local: clientId,
            auth: .trusted(expectedServerDeviceID: target.deviceID),
            trustStore: cliTrust
        )
        defer { sendSession.close() }
        let res = try MirageSyncTransferEngine.sendDirectory(
            session: sendSession,
            directory: srcDir,
            offer: offer
        )
        precondition(res.ok && !res.savedID.isEmpty)
        let savedBytes = try Data(contentsOf: importedDir.appending(path: res.savedID).appending(path: "scene.pkg"))
        precondition(savedBytes == payload)

        // 3. Remote trust revocation causes probe to return .authRejected (not marked online).
        try srvTrust.remove(deviceID: clientId.deviceID)
        let probeRevoked = MirageSyncClient.probeTrustedPeer(
            trusted[0],
            local: clientId,
            trustStore: cliTrust,
            connectTimeoutSeconds: 1.5,
            handshakeTimeoutSeconds: 2.0
        )
        guard case .authRejected(let revokedStatus) = probeRevoked,
              revokedStatus == MirageSyncProtocol.AuthStatus.pinRequired.rawValue else {
            preconditionFailure("Expected authRejected(pin_required) after remote revocation, got \(probeRevoked)")
        }

        // 4. Stopping the peer server makes it offline -> probe returns .unreachable -> absent from onlineTrustedPeers.
        server.stop()
        serverRunning = false
        let probeOffline = MirageSyncClient.probeTrustedPeer(
            trusted[0],
            local: clientId,
            trustStore: cliTrust,
            connectTimeoutSeconds: 1.0,
            handshakeTimeoutSeconds: 1.0
        )
        precondition(probeOffline == .unreachable)

        // 5. DHCP IP reuse protection: a different Mirage peer on the saved host:port is rejected by identity check.
        let otherServerId = makeIdentity(id: "OTHER-SRV-99", name: "StrangerPhone", platform: "android")
        let otherServer = MirageSyncServer(
            identity: otherServerId,
            trustStore: MirageSyncFileTrustStore(fileURL: root.appending(path: "other-trust.json")),
            pairingGate: MirageSyncPairingGate(),
            stagingRoot: root.appending(path: "other-stg", directoryHint: .isDirectory),
            delegate: handler
        )
        try otherServer.start(port: 0, loopbackOnly: true)
        defer { otherServer.stop() }
        let recycledIPPeer = MirageSyncTrustedPeer(
            deviceID: trusted[0].deviceID,
            deviceName: trusted[0].deviceName,
            platform: trusted[0].platform,
            fingerprintHex: trusted[0].fingerprintHex,
            pairedAtMs: trusted[0].pairedAtMs,
            lastHost: "127.0.0.1",
            lastPort: otherServer.boundPort,
            capabilities: trusted[0].capabilities
        )
        let probeWrongPeer = MirageSyncClient.probeTrustedPeer(
            recycledIPPeer,
            local: clientId,
            trustStore: cliTrust,
            connectTimeoutSeconds: 1.5,
            handshakeTimeoutSeconds: 2.0
        )
        guard case .authRejected = probeWrongPeer else {
            preconditionFailure("Expected authRejected for wrong device on recycled IP, got \(probeWrongPeer)")
        }

        // 6. Verify Bonjour precedence, deduplication, stale-host rejection, offline exclusion, and local trust removal.
        let verifiedManualPeer = MirageSyncTrustedPeer(
            deviceID: "MANUAL-VERIFIED-ONLINE",
            deviceName: "TabletManual",
            platform: "android",
            fingerprintHex: String(repeating: "b", count: 64),
            pairedAtMs: 1_000,
            lastHost: "192.168.1.42",
            lastPort: 7895,
            capabilities: [MirageSyncProtocol.Capability.rawVideo.rawValue]
        )
        let offlineSavedPeer = MirageSyncTrustedPeer(
            deviceID: "SAVED-OFFLINE-PEER",
            deviceName: "OfflinePhone",
            platform: "android",
            fingerprintHex: String(repeating: "c", count: 64),
            pairedAtMs: 1_000,
            lastHost: "192.168.1.77",
            lastPort: 7895,
            capabilities: [MirageSyncProtocol.Capability.rawVideo.rawValue]
        )
        let verifiedManualEntry = MirageSyncDiscoveredPeer(
            serviceName: "saved-\(verifiedManualPeer.deviceID)",
            deviceID: verifiedManualPeer.deviceID,
            name: verifiedManualPeer.deviceName,
            platform: verifiedManualPeer.platform,
            capabilities: verifiedManualPeer.capabilities,
            host: verifiedManualPeer.lastHost,
            port: verifiedManualPeer.lastPort
        )
        let staleAddressEntry = MirageSyncDiscoveredPeer(
            serviceName: "saved-\(offlineSavedPeer.deviceID)",
            deviceID: offlineSavedPeer.deviceID,
            name: offlineSavedPeer.deviceName,
            platform: offlineSavedPeer.platform,
            capabilities: offlineSavedPeer.capabilities,
            host: "192.168.1.99",
            port: 7895
        )
        let liveBonjour = MirageSyncDiscoveredPeer(
            serviceName: "ManualPhone-1",
            deviceID: serverId.deviceID,
            name: "ManualPhone Live",
            platform: "android",
            capabilities: serverId.capabilityWireStrings,
            host: "192.168.1.99",
            port: 9999
        )
        let dupBonjour = MirageSyncDiscoveredPeer(
            serviceName: "ManualPhone-dup",
            deviceID: serverId.deviceID,
            name: "ManualPhone Dup",
            platform: "android",
            capabilities: serverId.capabilityWireStrings,
            host: "192.168.1.100",
            port: 9998
        )
        let allTrusted = [trusted[0], verifiedManualPeer, offlineSavedPeer]
        let onlineCombined = MirageSyncPeerFilter.onlineTrustedPeers(
            discovered: [liveBonjour, dupBonjour],
            verifiedSaved: [verifiedTarget, verifiedManualEntry, staleAddressEntry],
            trusted: allTrusted
        )
        // Expected: liveBonjour (deduped, overrides verifiedTarget) + verifiedManualEntry; offlineSavedPeer excluded!
        precondition(onlineCombined.count == 2)
        precondition(onlineCombined[0] == liveBonjour)
        precondition(onlineCombined[1].deviceID == verifiedManualPeer.deviceID)
        precondition(onlineCombined[1].host == "192.168.1.42" && onlineCombined[1].port == 7895)

        // Removing local trust immediately drops the device even if verifiedSaved still held a stale entry.
        try cliTrust.remove(deviceID: serverId.deviceID)
        precondition(MirageSyncPeerFilter.onlineTrustedPeers(
            discovered: [],
            verifiedSaved: [verifiedTarget],
            trusted: cliTrust.list()
        ).isEmpty)

        // 7. Verify send() failure eviction classifier across pre-connect, connect, and post-connect phases.
        let connectEvictErrors: [Error] = [
            POSIXError(.ECONNREFUSED),
            POSIXError(.ETIMEDOUT),
            POSIXError(.EHOSTUNREACH),
            MirageSyncError.io("connection closed"),
            MirageSyncError.protocolError("unexpected banner"),
            MirageSyncError.authRejected(
                status: MirageSyncProtocol.AuthStatus.pinRequired.rawValue,
                message: ""
            ),
        ]
        for err in connectEvictErrors {
            precondition(
                MirageSyncPeerFilter.shouldEvictVerifiedPeer(
                    for: err,
                    didStartConnect: true,
                    connectedToPeer: false
                )
            )
        }
        precondition(
            !MirageSyncPeerFilter.shouldEvictVerifiedPeer(
                for: MirageSyncError.cancelled,
                didStartConnect: true,
                connectedToPeer: false
            )
        )
        for preConnectErr in [MirageSyncError.io("missing local file"), POSIXError(.ENOENT)] as [Error] {
            precondition(
                !MirageSyncPeerFilter.shouldEvictVerifiedPeer(
                    for: preConnectErr,
                    didStartConnect: false,
                    connectedToPeer: false
                )
            )
        }
        let postConnectRevokedErrors: [Error] = [
            MirageSyncError.authRejected(
                status: MirageSyncProtocol.AuthStatus.failed.rawValue,
                message: ""
            ),
            MirageSyncError.transferFailed(
                code: MirageSyncProtocol.ErrorCode.authFailed.rawValue,
                message: ""
            ),
            MirageSyncError.transferFailed(
                code: MirageSyncProtocol.ErrorCode.pinRequired.rawValue,
                message: ""
            ),
        ]
        for err in postConnectRevokedErrors {
            precondition(
                MirageSyncPeerFilter.shouldEvictVerifiedPeer(
                    for: err,
                    didStartConnect: true,
                    connectedToPeer: true
                )
            )
        }
        let postConnectTransientErrors: [Error] = [
            MirageSyncError.transferFailed(
                code: MirageSyncProtocol.ErrorCode.userDeclined.rawValue,
                message: ""
            ),
            MirageSyncError.transferFailed(
                code: MirageSyncProtocol.ErrorCode.busy.rawValue,
                message: ""
            ),
            POSIXError(.ECONNRESET),
        ]
        for err in postConnectTransientErrors {
            precondition(
                !MirageSyncPeerFilter.shouldEvictVerifiedPeer(
                    for: err,
                    didStartConnect: true,
                    connectedToPeer: true
                )
            )
        }

        // 8. Verify deterministic deviceID tie-breaking when two verified saved peers share the same name.
        let sameNameTrustedA = MirageSyncTrustedPeer(
            deviceID: "TIE-PEER-A",
            deviceName: "PixelPhone",
            platform: "android",
            fingerprintHex: String(repeating: "d", count: 64),
            pairedAtMs: 1_000,
            lastHost: "192.168.1.51",
            lastPort: 7895,
            capabilities: [MirageSyncProtocol.Capability.rawVideo.rawValue]
        )
        let sameNameTrustedB = MirageSyncTrustedPeer(
            deviceID: "TIE-PEER-B",
            deviceName: "PixelPhone",
            platform: "android",
            fingerprintHex: String(repeating: "e", count: 64),
            pairedAtMs: 1_000,
            lastHost: "192.168.1.52",
            lastPort: 7895,
            capabilities: [MirageSyncProtocol.Capability.rawVideo.rawValue]
        )
        let sameNameEntryA = MirageSyncDiscoveredPeer(
            serviceName: "saved-\(sameNameTrustedA.deviceID)",
            deviceID: sameNameTrustedA.deviceID,
            name: sameNameTrustedA.deviceName,
            platform: sameNameTrustedA.platform,
            capabilities: sameNameTrustedA.capabilities,
            host: sameNameTrustedA.lastHost,
            port: sameNameTrustedA.lastPort
        )
        let sameNameEntryB = MirageSyncDiscoveredPeer(
            serviceName: "saved-\(sameNameTrustedB.deviceID)",
            deviceID: sameNameTrustedB.deviceID,
            name: sameNameTrustedB.deviceName,
            platform: sameNameTrustedB.platform,
            capabilities: sameNameTrustedB.capabilities,
            host: sameNameTrustedB.lastHost,
            port: sameNameTrustedB.lastPort
        )
        let orderedForward = MirageSyncPeerFilter.onlineTrustedPeers(
            discovered: [],
            verifiedSaved: [sameNameEntryA, sameNameEntryB],
            trusted: [sameNameTrustedA, sameNameTrustedB]
        )
        let orderedReversed = MirageSyncPeerFilter.onlineTrustedPeers(
            discovered: [],
            verifiedSaved: [sameNameEntryB, sameNameEntryA],
            trusted: [sameNameTrustedB, sameNameTrustedA]
        )
        precondition(orderedForward.map(\.deviceID) == ["TIE-PEER-A", "TIE-PEER-B"])
        precondition(orderedReversed == orderedForward)
    }
}
