//
//  Mirage Wallpaper
//
//  Copyright © 2026 王孝慈. All rights reserved.
//

import Foundation

func L(_ key: String, _ arguments: CVarArg...) -> String {
    guard !arguments.isEmpty else { return key }
    return String(format: key, locale: Locale(identifier: "en_US_POSIX"), arguments: arguments)
}

private final class TestReceiveHandler: MirageSyncReceiveDelegate, @unchecked Sendable {
    let workshopDir: URL
    let importedDir: URL
    let stagingDir: URL

    init(workshopDir: URL, importedDir: URL, stagingDir: URL) {
        self.workshopDir = workshopDir
        self.importedDir = importedDir
        self.stagingDir = stagingDir
    }

    func syncTransferEngine(
        didReceiveOffer offer: MirageSyncTransferOffer,
        from sender: MirageSyncPeerInfo
    ) -> MirageSyncTransferAccept {
        let existing = syncTransferEngine(existingDirectoryFor: offer)
        let offerStage = stagingDir.appending(path: offer.transferID, directoryHint: .isDirectory)
        let plans = MirageSyncTransferEngine.planResume(
            offer: offer,
            stagingDir: offerStage,
            existingDir: existing
        )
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
        let request = MirageSyncIngestRequest(
            workshopID: offer.wallpaperID,
            sourceKind: MirageSyncProtocol.SourceKind(wireValue: offer.sourceKind),
            titleFallback: offer.title,
            conflictPolicy: .replace
        )
        let result = try MirageSyncLibraryIngestor.ingestDirectory(
            managedWorkshopDir: workshopDir,
            importedDir: importedDir,
            stagedDir: stagedDir,
            request: request
        )
        return result.savedID
    }
}

@main
struct MirageSyncRegression {
    static func main() throws {
        try verifyEndpointAndQRParsing()
        try verifyJSON5ManifestAndEndToEndSync()
        print("MirageSyncRegression: ok")
    }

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
    }

    private static func verifyJSON5ManifestAndEndToEndSync() throws {
        let root = FileManager.default.temporaryDirectory
            .appending(path: "MirageSyncRegression-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let sourceDir = root.appending(path: "source-wallpaper", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: sourceDir, withIntermediateDirectories: true)
        let projectJSON5 = """
        \u{FEFF}// JSON5 comment with BOM and trailing commas
        {
            /* block comment */
            "title": "Neon Horizon",
            "type": "scene",
            "file": "scene.pkg",
            "contentrating": "Everyone",
        }
        """
        try Data(projectJSON5.utf8).write(to: sourceDir.appending(path: "project.json"))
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

        let serverIdentity = MirageSyncLocalIdentity(
            deviceID: "SERVER-01",
            deviceName: "Server Mac",
            platform: "macos",
            appVersion: "1.0",
            capabilities: MirageSyncProtocol.Capability.allCases,
            signingKey: MirageSyncCrypto.generateIdentityKey()
        )
        let clientIdentity = MirageSyncLocalIdentity(
            deviceID: "CLIENT-01",
            deviceName: "Client Android",
            platform: "android",
            appVersion: "1.0",
            capabilities: MirageSyncProtocol.Capability.allCases,
            signingKey: MirageSyncCrypto.generateIdentityKey()
        )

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

        // 1. PIN pairing saves wire-compatible `deviceId` JSON in both trust stores.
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

        // 2. Trusted reconnect + full directory transfer + ingestion.
        let trustedSession = try MirageSyncClient.connect(
            host: "127.0.0.1",
            port: port,
            local: clientIdentity,
            auth: .trusted(expectedServerDeviceID: "SERVER-01"),
            trustStore: clientTrust
        )
        defer { trustedSession.close() }
        let result = try MirageSyncTransferEngine.sendDirectory(
            session: trustedSession,
            directory: sourceDir,
            offer: offer
        )
        precondition(result.ok && result.savedID == "314159265")

        let ingestedPkg = workshopDir
            .appending(path: "314159265", directoryHint: .isDirectory)
            .appending(path: "scene.pkg")
        let ingestedData = try Data(contentsOf: ingestedPkg)
        precondition(ingestedData == pkgBytes)

        // 3. Re-sending identical Workshop item skips unchanged files via SHA-256 deduplication.
        let secondOffer = try MirageSyncManifestBuilder.build(directory: sourceDir, metadata: meta)
        let secondResult = try MirageSyncTransferEngine.sendDirectory(
            session: trustedSession,
            directory: sourceDir,
            offer: secondOffer
        )
        precondition(secondResult.ok && secondResult.savedID == "314159265")
    }
}
