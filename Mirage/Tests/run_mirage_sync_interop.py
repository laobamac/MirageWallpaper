#!/usr/bin/env python3
#
#  Mirage Wallpaper
#
#  Copyright © 2026 王孝慈. All rights reserved.
#
"""
End-to-end JVM (MirageMobile) <-> Swift (MirageWallpaper) cross-language TCP interop harness.
Compiles actual Android pure-Java sync sources and actual macOS Swift sync sources and runs
bidirectional loopback TCP scenarios covering SPAKE2, QR, trusted reconnect, trust revocation,
10,000-file (>1.1 MiB) manifests, concurrent duplicate transferID rejection (ERR_BUSY), and v1 rejection.
"""

from pathlib import Path
import argparse
import os
import shutil
import subprocess
import sys
import tempfile


SWIFT_HARNESS = r'''
import CryptoKit
import Darwin
import Foundation

func L(_ key: String, _ arguments: CVarArg...) -> String {
    guard !arguments.isEmpty else { return key }
    return String(format: key, locale: Locale(identifier: "en_US_POSIX"), arguments: arguments)
}

final class Box<T: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var val: T
    init(_ v: T) { val = v }
    func get() -> T { lock.withLock { val } }
    func set(_ v: T) { lock.withLock { val = v } }
    func update(_ fn: (inout T) -> Void) { lock.withLock { fn(&val) } }
}

final class InteropDelegate: MirageSyncReceiveDelegate, @unchecked Sendable {
    let workshopDir: URL
    let importedDir: URL
    let stagingDir: URL
    private let lock = NSLock()
    var holdFirstOffer = false
    var holdSem = DispatchSemaphore(value: 0)
    var onOfferSignal: DispatchSemaphore?
    private(set) var offerCount = 0

    init(workshopDir: URL, importedDir: URL, stagingDir: URL) {
        self.workshopDir = workshopDir
        self.importedDir = importedDir
        self.stagingDir = stagingDir
    }

    func syncTransferEngine(
        didReceiveOffer offer: MirageSyncTransferOffer,
        from sender: MirageSyncPeerInfo
    ) -> MirageSyncTransferAccept {
        let shouldHold: Bool = lock.withLock {
            offerCount += 1
            let flag = holdFirstOffer
            holdFirstOffer = false
            return flag
        }
        onOfferSignal?.signal()
        if shouldHold {
            _ = holdSem.wait(timeout: .now() + 15)
        }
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
        let request = MirageSyncIngestRequest(
            workshopID: offer.wallpaperID,
            sourceKind: MirageSyncProtocol.SourceKind(wireValue: offer.sourceKind),
            titleFallback: offer.title,
            conflictPolicy: .replace
        )
        let res = try MirageSyncLibraryIngestor.ingestDirectory(
            managedWorkshopDir: workshopDir,
            importedDir: importedDir,
            stagedDir: stagedDir,
            request: request,
            isAuthorized: isAuthorized,
            isCancelled: isCancelled
        )
        return res.savedID
    }
}

func makeIdentity(id: String, name: String, platform: String) -> MirageSyncLocalIdentity {
    MirageSyncLocalIdentity(
        deviceID: id,
        deviceName: name,
        platform: platform,
        appVersion: "2.0",
        capabilities: MirageSyncProtocol.Capability.allCases,
        signingKey: MirageSyncCrypto.generateIdentityKey()
    )
}

func dialRaw(port: UInt16) throws -> Int32 {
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

@main
struct SwiftInteropHarness {
    static func main() throws {
        let args = CommandLine.arguments
        guard args.count >= 2 else {
            fatalError("Usage: SwiftInteropHarness <mode> ...")
        }
        switch args[1] {
        case "manifest-fp":
            try runManifestFPCheck(args: args)
        case "swift-server":
            try runSwiftServer(rootPath: args[2])
        case "swift-client-suite":
            try runSwiftClientSuite(
                rootPath: args[2],
                port: UInt16(args[3])!,
                serverDeviceID: args[4],
                ctrlFile: args[5],
                ackFile: args[6]
            )
        default:
            fatalError("Unknown mode: \(args[1])")
        }
    }

    static func runManifestFPCheck(args: [String]) throws {
        let dir = URL(fileURLWithPath: args[2], isDirectory: true)
        let tid = args[3]
        let meta = MirageSyncManifestBuilder.Metadata(
            transferID: tid,
            wallpaperID: "123456789",
            sourceKind: .workshop,
            contentRating: "Everyone",
            description: "Cross-lang FP",
            baked: false,
            dependencyID: "",
            titleOverride: "Interop Title"
        )
        let offer = try MirageSyncManifestBuilder.build(directory: dir, metadata: meta)
        let fp = MirageSyncCrypto.manifestFingerprint(for: offer)
        let w = try MirageSyncSPAKE2.derivePasswordScalar(pin: "482913")
        print("FP=\(fp)")
        print("W=\(MirageSyncCrypto.hexEncode(w.bigEndianData))")
        fflush(stdout)
    }

    static func runSwiftClientSuite(
        rootPath: String,
        port: UInt16,
        serverDeviceID: String,
        ctrlFile: String,
        ackFile: String
    ) throws {
        let root = URL(fileURLWithPath: rootPath, isDirectory: true)
        let cliID = makeIdentity(id: "SWIFT-INTEROP-CLI", name: "SwiftMac", platform: "macos")
        let trust = MirageSyncFileTrustStore(fileURL: root.appending(path: "swift-cli-trust.json"))

        func sendCtrl(_ cmd: String) throws -> String {
            try Data().write(to: URL(fileURLWithPath: ackFile))
            _ = try? FileManager.default.removeItem(atPath: ackFile)
            try Data(cmd.utf8).write(to: URL(fileURLWithPath: ctrlFile), options: .atomic)
            let deadline = Date().addingTimeInterval(15)
            while Date() < deadline {
                if FileManager.default.fileExists(atPath: ackFile),
                   let data = try? Data(contentsOf: URL(fileURLWithPath: ackFile)),
                   let text = String(data: data, encoding: .utf8),
                   !text.isEmpty {
                    _ = try? FileManager.default.removeItem(atPath: ackFile)
                    return text.trimmingCharacters(in: .whitespacesAndNewlines)
                }
                Thread.sleep(forTimeInterval: 0.01)
            }
            fatalError("Timeout waiting for ctrl ack for \(cmd)")
        }

        // 1. Legacy v1 CLIENT_HELLO -> SERVER_HELLO(version_mismatch)
        do {
            let fd = try dialRaw(port: port)
            let tr = MirageSyncTransport(socket: fd)
            defer { tr.close() }
            try tr.exchangeMagic(idleTimeout: 5)
            let v1Hello = try JSONSerialization.data(withJSONObject: [
                "version": 1,
                "ephemeralPub": MirageSyncCrypto.generateEphemeralKey().publicKey.x963Representation.base64EncodedString(),
                "clientNonce": MirageSyncCrypto.randomBytes(32).base64EncodedString(),
            ])
            try tr.writePlainFrame(type: .clientHello, payload: v1Hello, idleTimeout: 5)
            let sh = try tr.readPlainFrame(maximum: MirageSyncProtocol.maxHandshakeFrame, idleTimeout: 5)
            let d = try sh.jsonDictionary()
            precondition(
                sh.type == .serverHello
                    && MirageSyncProtocol.int64Value(d["version"]) == Int64(MirageSyncProtocol.version)
                    && MirageSyncProtocol.nonNullString(d["status"]) == MirageSyncProtocol.AuthStatus.versionMismatch.rawValue
            )
        }

        // 2. SPAKE2 PIN: 4 disconnect probes after SERVER_HELLO + 5th attempt with valid PIN -> OK!
        let pin1 = try sendCtrl("OPEN_PIN")
        let dummyW = try MirageSyncSPAKE2.derivePasswordScalar(pin: "000000")
        for _ in 0..<4 {
            let fd = try dialRaw(port: port)
            let tr = MirageSyncTransport(socket: fd)
            defer { tr.close() }
            try tr.exchangeMagic(idleTimeout: 5)
            let ch = try JSONSerialization.data(withJSONObject: [
                "version": MirageSyncProtocol.version,
                "kex": MirageSyncProtocol.KeyExchangeMode.spake2P256.rawValue,
                "pakePub": MirageSyncSPAKE2.makeClientShare(
                    x: MirageSyncSPAKE2.randomNonZeroScalar(), w: dummyW
                ).base64EncodedString(),
                "clientNonce": MirageSyncCrypto.randomBytes(32).base64EncodedString(),
            ])
            try tr.writePlainFrame(type: .clientHello, payload: ch, idleTimeout: 5)
            let sh = try tr.readPlainFrame(maximum: MirageSyncProtocol.maxHandshakeFrame, idleTimeout: 5)
            let shStatus = MirageSyncProtocol.nonNullString(try sh.jsonDictionary()["status"])
            precondition(shStatus == "ok")
        }
        let s5 = try MirageSyncClient.connect(
            host: "127.0.0.1",
            port: port,
            local: cliID,
            auth: .pin(pin1),
            trustStore: trust
        )
        let javaSafety = try sendCtrl("LAST_SAFETY")
        precondition(s5.safetyCode == javaSafety)
        precondition(s5.remotePeer.deviceID == serverDeviceID)
        precondition(s5.remotePeer.maxOfferFrame == MirageSyncProtocol.maxOfferFrame)
        s5.close()

        // 3. Trusted reconnect & multi-file transfer (project.json + binary asset + nested file)
        let smallDir = root.appending(path: "swift-to-java-small", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: smallDir.appending(path: "assets"), withIntermediateDirectories: true)
        let pj = Data("{\"title\":\"SwiftToJava\",\"type\":\"scene\",\"file\":\"scene.pkg\"}".utf8)
        let bin = MirageSyncCrypto.randomBytes(300_000)
        let nested = Data("nested-payload-v2".utf8)
        try pj.write(to: smallDir.appending(path: "project.json"))
        try bin.write(to: smallDir.appending(path: "scene.pkg"))
        try nested.write(to: smallDir.appending(path: "assets/info.txt"))
        let smallOffer = try MirageSyncManifestBuilder.build(directory: smallDir)
        do {
            let s = try MirageSyncClient.connect(
                host: "127.0.0.1",
                port: port,
                local: cliID,
                auth: .trusted(expectedServerDeviceID: serverDeviceID),
                trustStore: trust
            )
            defer { s.close() }
            let res = try MirageSyncTransferEngine.sendDirectory(session: s, directory: smallDir, offer: smallOffer)
            precondition(res.ok && !res.savedID.isEmpty)
            let scenePkg = smallOffer.files.first(where: { $0.path == "scene.pkg" })!
            let verifiedJava = try sendCtrl("VERIFY_INGEST|\(res.savedID)|\(scenePkg.sha256)")
            precondition(verifiedJava == "MATCH")
        }

        // 4. 10,000-file (>1.1 MiB) offer Swift -> Java end-to-end
        let largeDir = root.appending(path: "swift-to-java-10k", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: largeDir.appending(path: "many/sub"), withIntermediateDirectories: true)
        try pj.write(to: largeDir.appending(path: "project.json"))
        try MirageSyncCrypto.randomBytes(16_384).write(to: largeDir.appending(path: "scene.pkg"))
        for idx in 2..<10_000 {
            let sub = largeDir.appending(path: "many/sub/f_\(idx).dat")
            FileManager.default.createFile(atPath: sub.path, contents: Data())
        }
        let largeOffer = try MirageSyncManifestBuilder.build(directory: largeDir)
        precondition(largeOffer.files.count == 10_000)
        let encodedLargeLen = try MirageSyncProtocol.encodeOffer(largeOffer).count
        precondition(encodedLargeLen > MirageSyncProtocol.maxEncryptedFrame)
        do {
            let s = try MirageSyncClient.connect(
                host: "127.0.0.1",
                port: port,
                local: cliID,
                auth: .trusted(expectedServerDeviceID: serverDeviceID),
                trustStore: trust
            )
            defer { s.close() }
            let res = try MirageSyncTransferEngine.sendDirectory(session: s, directory: largeDir, offer: largeOffer)
            precondition(res.ok && !res.savedID.isEmpty)
        }

        // 5. Concurrent same-transferID on Java server -> second gets ERR_BUSY while first finishes!
        // (Mixed-case UUID alias mutual exclusion against the macOS/Swift server is covered in Phase 3.)
        do {
            let busyID = UUID().uuidString.lowercased()
            let busyOffer = smallOffer.withTransferID(busyID)
            _ = try sendCtrl("HOLD_NEXT_OFFER")
            let s1 = try MirageSyncClient.connect(
                host: "127.0.0.1",
                port: port,
                local: cliID,
                auth: .trusted(expectedServerDeviceID: serverDeviceID),
                trustStore: trust
            )
            defer { s1.close() }
            let s1Done = DispatchSemaphore(value: 0)
            let s1Ok = Box<Bool>(false)
            let s1SavedID = Box<String>("")
            DispatchQueue.global().async {
                defer { s1Done.signal() }
                if let r = try? MirageSyncTransferEngine.sendDirectory(session: s1, directory: smallDir, offer: busyOffer), r.ok {
                    s1SavedID.set(r.savedID)
                    s1Ok.set(true)
                }
            }
            let enteredStatus = try sendCtrl("WAIT_OFFER_ENTERED")
            precondition(enteredStatus == "ENTERED")
            let s2 = try MirageSyncClient.connect(
                host: "127.0.0.1",
                port: port,
                local: cliID,
                auth: .trusted(expectedServerDeviceID: serverDeviceID),
                trustStore: trust
            )
            defer { s2.close() }
            var gotBusy = false
            do {
                _ = try MirageSyncTransferEngine.sendDirectory(session: s2, directory: smallDir, offer: busyOffer)
            } catch MirageSyncError.transferFailed(let code, _) {
                gotBusy = (code == MirageSyncProtocol.ErrorCode.busy.rawValue)
            }
            _ = try sendCtrl("RELEASE_HELD_OFFER")
            precondition(s1Done.wait(timeout: .now() + 15) == .success)
            precondition(gotBusy && s1Ok.get() && !s1SavedID.get().isEmpty)
            let scenePkg = smallOffer.files.first(where: { $0.path == "scene.pkg" })!
            let busyVerified = try sendCtrl("VERIFY_INGEST|\(s1SavedID.get())|\(scenePkg.sha256)")
            precondition(busyVerified == "MATCH")
        }

        // 6. Trust revocation non-resurrection race on Java server
        do {
            _ = try sendCtrl("ENABLE_RACE_REMOVE|\(cliID.deviceID)")
            var raceRejected = false
            do {
                _ = try MirageSyncClient.connect(
                    host: "127.0.0.1",
                    port: port,
                    local: cliID,
                    auth: .trusted(expectedServerDeviceID: serverDeviceID),
                    trustStore: trust
                )
            } catch MirageSyncError.authRejected(let status, _) {
                raceRejected = (status == MirageSyncProtocol.AuthStatus.pinRequired.rawValue)
            }
            precondition(raceRejected)
            let hasPeerAfter = try sendCtrl("HAS_PEER|\(cliID.deviceID)")
            precondition(hasPeerAfter == "NO")
        }

        // 7. QR pairing URI from Java -> Swift client
        do {
            let qrUri = try sendCtrl("OPEN_QR")
            let qr = try MirageSyncQRPairingPayload(uriString: qrUri)
            precondition(qr.version == MirageSyncProtocol.version)
            let sQr = try MirageSyncClient.connect(
                host: "127.0.0.1",
                port: qr.port,
                local: cliID,
                auth: .qr(token: qr.token, expectedServerFingerprint: qr.fingerprintHex),
                trustStore: trust
            )
            let qrSafety = try sendCtrl("LAST_SAFETY")
            precondition(sQr.safetyCode == qrSafety)
            sQr.close()
        }

        // 7b. Revoke peer trust during Java ReceiveDelegate.onOffer -> ERR_AUTH_FAILED + onTransferAborted clears delegate busy flag
        do {
            let revokeOffer = smallOffer.withTransferID(UUID().uuidString)
            let revokeArmed = try sendCtrl("REVOKE_ON_NEXT_OFFER|\(cliID.deviceID)")
            precondition(revokeArmed == "OK")
            let sRev = try MirageSyncClient.connect(
                host: "127.0.0.1",
                port: port,
                local: cliID,
                auth: .trusted(expectedServerDeviceID: serverDeviceID),
                trustStore: trust
            )
            defer { sRev.close() }
            var gotAuthFailed = false
            do {
                _ = try MirageSyncTransferEngine.sendDirectory(session: sRev, directory: smallDir, offer: revokeOffer)
            } catch MirageSyncError.transferFailed(let code, _) {
                gotAuthFailed = (code == MirageSyncProtocol.ErrorCode.authFailed.rawValue)
            }
            precondition(gotAuthFailed)
            let abortedStatus = try sendCtrl("WAIT_ABORTED|\(revokeOffer.transferID)")
            let busyAfterAbort = try sendCtrl("IS_DELEGATE_BUSY")
            let hasPeerAfterAbort = try sendCtrl("HAS_PEER|\(cliID.deviceID)")
            precondition(abortedStatus == "ABORTED_MATCH")
            precondition(busyAfterAbort == "NO")
            precondition(hasPeerAfterAbort == "NO")
        }

        // 8. 5 disconnect probes after SERVER_HELLO -> 6th attempt rejected with lockedOut / closed
        do {
            _ = try sendCtrl("OPEN_PIN")
            var okCount = 0
            for _ in 0..<8 {
                do {
                    let fd = try dialRaw(port: port)
                    let tr = MirageSyncTransport(socket: fd)
                    defer { tr.close() }
                    try tr.exchangeMagic(idleTimeout: 5)
                    let ch = try JSONSerialization.data(withJSONObject: [
                        "version": MirageSyncProtocol.version,
                        "kex": MirageSyncProtocol.KeyExchangeMode.spake2P256.rawValue,
                        "pakePub": MirageSyncSPAKE2.makeClientShare(
                            x: MirageSyncSPAKE2.randomNonZeroScalar(), w: dummyW
                        ).base64EncodedString(),
                        "clientNonce": MirageSyncCrypto.randomBytes(32).base64EncodedString(),
                    ])
                    try tr.writePlainFrame(type: .clientHello, payload: ch, idleTimeout: 5)
                    let sh = try tr.readPlainFrame(maximum: MirageSyncProtocol.maxHandshakeFrame, idleTimeout: 5)
                    if MirageSyncProtocol.nonNullString(try sh.jsonDictionary()["status"]) == "ok" {
                        okCount += 1
                    }
                } catch {}
            }
            precondition(okCount == 5)
        }

        print("SWIFT_CLIENT_SUITE=OK")
        fflush(stdout)
    }

    static func runSwiftServer(rootPath: String) throws {
        let root = URL(fileURLWithPath: rootPath, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let srvID = makeIdentity(id: "SWIFT-INTEROP-SRV", name: "SwiftMacSrv", platform: "macos")
        let baseTrust = MirageSyncFileTrustStore(fileURL: root.appending(path: "swift-srv-trust.json"))
        let gate = MirageSyncPairingGate()
        let workshopDir = root.appending(path: "ws", directoryHint: .isDirectory)
        let importedDir = root.appending(path: "imp", directoryHint: .isDirectory)
        let stagingDir = root.appending(path: "stg", directoryHint: .isDirectory)
        let delegate = InteropDelegate(workshopDir: workshopDir, importedDir: importedDir, stagingDir: stagingDir)
        let lastSafety = Box<String>("")

        let server = MirageSyncServer(
            identity: srvID,
            trustStore: baseTrust,
            pairingGate: gate,
            stagingRoot: stagingDir,
            delegate: delegate,
            handlers: MirageSyncServer.Handlers(onPeerConnected: { _, safety in
                lastSafety.set(safety)
            })
        )
        try server.start(port: 0, loopbackOnly: true)
        defer { server.stop() }

        print("READY|\(server.boundPort)|\(srvID.deviceID)")
        fflush(stdout)

        while let line = readLine() {
            let parts = line.split(separator: "|", omittingEmptySubsequences: false).map(String.init)
            guard !parts.isEmpty else { continue }
            switch parts[0] {
            case "QUIT":
                print("BYE")
                fflush(stdout)
                return
            case "OPEN_PIN":
                print(gate.openPINWindow())
            case "OPEN_QR":
                let tok = gate.openQRWindow()
                let uri = MirageSyncQRPairingPayload(
                    version: MirageSyncProtocol.version,
                    host: "127.0.0.1",
                    port: server.boundPort,
                    fingerprintHex: srvID.fingerprintHex,
                    token: tok,
                    deviceID: srvID.deviceID,
                    deviceName: srvID.deviceName
                ).uriString
                print(uri)
            case "LAST_SAFETY":
                print(lastSafety.get())
            case "REMOVE_PEER":
                try? baseTrust.remove(deviceID: parts[1])
                server.disconnectPeer(deviceID: parts[1])
                print("OK")
            case "HAS_PEER":
                print(baseTrust.find(deviceID: parts[1]) == nil ? "NO" : "YES")
            case "VERIFY_INGEST":
                let savedID = parts[1]
                let expectedSha = parts[2]
                let f = importedDir.appending(path: savedID).appending(path: "scene.pkg")
                if let sha = try? MirageSyncManifestBuilder.sha256File(at: f), sha == expectedSha {
                    print("MATCH")
                } else {
                    print("MISMATCH")
                }
            case "HOLD_NEXT_OFFER":
                delegate.holdSem = DispatchSemaphore(value: 0)
                delegate.onOfferSignal = DispatchSemaphore(value: 0)
                delegate.holdFirstOffer = true
                print("OK")
            case "WAIT_OFFER_ENTERED":
                let ok = delegate.onOfferSignal?.wait(timeout: .now() + 10) == .success
                print(ok ? "ENTERED" : "TIMEOUT")
            case "RELEASE_HELD_OFFER":
                delegate.holdSem.signal()
                print("OK")
            default:
                print("UNKNOWN")
            }
            fflush(stdout)
        }
    }
}
'''

JAVA_HARNESS = r'''
import cn.mirage.mobilehelper.sync.SyncClient;
import cn.mirage.mobilehelper.sync.SyncCrypto;
import cn.mirage.mobilehelper.sync.SyncHandshake;
import cn.mirage.mobilehelper.sync.SyncManifestBuilder;
import cn.mirage.mobilehelper.sync.SyncProtocol;
import cn.mirage.mobilehelper.sync.SyncServer;
import cn.mirage.mobilehelper.sync.SyncSpake2;
import cn.mirage.mobilehelper.sync.SyncTransferEngine;
import cn.mirage.mobilehelper.sync.SyncTransport;
import cn.mirage.mobilehelper.sync.SyncTrustStore;
import org.json.JSONObject;

import java.io.BufferedReader;
import java.io.File;
import java.io.InputStreamReader;
import java.net.Socket;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Path;
import java.security.KeyPair;
import java.security.MessageDigest;
import java.util.Arrays;
import java.util.List;
import java.util.Locale;
import java.util.UUID;
import java.util.concurrent.CountDownLatch;
import java.util.concurrent.TimeUnit;
import java.util.concurrent.atomic.AtomicBoolean;
import java.util.concurrent.atomic.AtomicReference;

public final class JavaInteropHarness {
    private static byte[] hexDecode(String hex) {
        byte[] out = new byte[hex.length() / 2];
        for (int i = 0; i < out.length; i++) {
            out[i] = (byte) Integer.parseInt(hex.substring(i * 2, i * 2 + 2), 16);
        }
        return out;
    }

    private static SyncHandshake.LocalIdentity makeIdentity(String id, String name, String platform) throws Exception {
        KeyPair kp = SyncCrypto.generateP256KeyPair();
        return new SyncHandshake.LocalIdentity(
                id,
                name,
                platform,
                "2.0",
                List.of(SyncProtocol.CAP_RAW_VIDEO, SyncProtocol.CAP_RAW_SCENE,
                        SyncProtocol.CAP_RAW_WEB, SyncProtocol.CAP_RESUME),
                kp);
    }

    private static void require(boolean cond, String msg) {
        if (!cond) {
            throw new AssertionError("Assertion failed: " + msg);
        }
    }

    private static String canonicalTransferId(String raw) {
        return raw == null ? "" : raw.toLowerCase(Locale.ROOT);
    }

    private static File resolveStageDir(File stagingRoot, String transferId) {
        File canonical = new File(stagingRoot, canonicalTransferId(transferId));
        if (canonical.exists()) {
            return canonical;
        }
        return new File(stagingRoot, transferId);
    }

    public static void main(String[] args) throws Exception {
        String mode = args[0];
        switch (mode) {
            case "spake2-check" -> runSpake2AndManifestCheck(args);
            case "java-server" -> runJavaServer(args[1], args[2], args[3]);
            case "java-client-suite" -> runJavaClientSuite(args[1], Integer.parseInt(args[2]), args[3], args[4], args[5]);
            default -> throw new IllegalArgumentException("Unknown mode: " + mode);
        }
    }

    private static void runSpake2AndManifestCheck(String[] args) throws Exception {
        // 1. Exact RFC 9382 Appendix B vectors on Java SyncSpake2
        SyncSpake2.Scalar w = SyncSpake2.Scalar.fromBigEndian32(
                hexDecode("2ee57912099d31560b3a44b1184b9b4866e904c49d12ac5042c97dca461b1a5f"));
        SyncSpake2.Scalar x = SyncSpake2.Scalar.fromBigEndian32(
                hexDecode("43dd0fd7215bdcb482879fca3220c6a968e66d70b1356cac18bb26c84a78d729"));
        SyncSpake2.Scalar y = SyncSpake2.Scalar.fromBigEndian32(
                hexDecode("dcb60106f276b02606d8ef0a328c02e4b629f84f89786af5befb0bc75b6e66be"));

        byte[] pA = SyncSpake2.makeClientShare(x, w);
        byte[] pB = SyncSpake2.makeServerShare(y, w);
        require("04a56fa807caaa53a4d28dbb9853b9815c61a411118a6fe516a8798434751470f9010153ac33d0d5f2047ffdb1a3e42c9b4e6be662766e1eeb4116988ede5f912c"
                .equals(SyncCrypto.hexEncode(pA)), "RFC9382 pA");
        require("0406557e482bd03097ad0cbaa5df82115460d951e3451962f1eaf4367a420676d09857ccbc522686c83d1852abfa8ed6e4a1155cf8f1543ceca528afb591a1e0b7"
                .equals(SyncCrypto.hexEncode(pB)), "RFC9382 pB");
        byte[] kC = SyncSpake2.computeClientSharedPoint(x, w, pB);
        byte[] kS = SyncSpake2.computeServerSharedPoint(y, w, pA);
        require(Arrays.equals(kC, kS), "kClient == kServer");
        require("0412af7e89717850671913e6b469ace67bd90a4df8ce45c2af19010175e37eed69f75897996d539356e2fa6a406d528501f907e04d97515fbe83db277b715d3325"
                .equals(SyncCrypto.hexEncode(kC)), "RFC9382 K");
        SyncSpake2.Spake2Keys keys = SyncSpake2.deriveTranscriptAndKeys(
                "server".getBytes(StandardCharsets.US_ASCII),
                "client".getBytes(StandardCharsets.US_ASCII),
                pA, pB, kC, w.bigEndianData(), new byte[0]);
        require("0e0672dc86f8e45565d338b0540abe69".equals(SyncCrypto.hexEncode(keys.ke())), "ke");
        require("15bdf72e2b35b5c9e5663168e960a91b".equals(SyncCrypto.hexEncode(keys.ka())), "ka");
        require("00c12546835755c86d8c0db7851ae86fa9fa3406c3b781b93d804485430ca27a".equals(SyncCrypto.hexEncode(keys.kcA())), "kcA");
        require("f57e5a15247ce574c8d08130ab6a32e16987719f09558513d6374602e8840df5".equals(SyncCrypto.hexEncode(keys.kcB())), "kcB");
        require("2b3ab7168fff6833da9dd3cc649f70f9d899fe241f04479d822cace851a4269b".equals(SyncCrypto.hexEncode(keys.cA())), "cA");
        require("16a5b579c0c3eb0a461745165c1e88575e5e6e1c54ad076cbef93f33132cd917".equals(SyncCrypto.hexEncode(keys.cB())), "cB");

        // Constant-time infinity test
        SyncSpake2.Scalar zero = SyncSpake2.Scalar.fromBigEndian32(new byte[32]);
        SyncSpake2.Scalar wPin = SyncSpake2.derivePasswordScalar("482913");
        byte[] pAInf = SyncSpake2.makeClientShare(zero, wPin);
        byte[] fallback = SyncCrypto.randomBytes(65);
        SyncSpake2.ServerSharedPointResult ctInf = SyncSpake2.computeServerSharedPointConstantTime(
                y, wPin, pAInf, fallback);
        require(ctInf.invalidShare() && Arrays.equals(ctInf.sharedK(), fallback), "CT inf selects fallback");
        SyncSpake2.ServerSharedPointResult ctOk = SyncSpake2.computeServerSharedPointConstantTime(
                y, wPin, SyncSpake2.makeClientShare(x, wPin), fallback);
        require(!ctOk.invalidShare(), "CT valid not inf");

        File dir = new File(args[1]);
        String tid = args[2];
        SyncManifestBuilder.Metadata meta = new SyncManifestBuilder.Metadata(
                tid, "123456789", SyncProtocol.SOURCE_WORKSHOP, "Everyone", "Cross-lang FP",
                false, "", "Interop Title", null);
        SyncProtocol.TransferOffer offer = SyncManifestBuilder.build(dir, meta, () -> false, null);
        System.out.println("FP=" + SyncCrypto.manifestFingerprint(offer));
        System.out.println("W=" + SyncCrypto.hexEncode(wPin.bigEndianData()));
    }

    private static final class HookedStore implements SyncTrustStore.Store {
        final SyncTrustStore.InMemoryStore inner = new SyncTrustStore.InMemoryStore();
        volatile Runnable beforeUpdate;

        @Override public SyncTrustStore.TrustedPeer find(String deviceId) { return inner.find(deviceId); }
        @Override public SyncTrustStore.TrustedPeerEntry findWithGeneration(String deviceId) {
            return inner.findWithGeneration(deviceId);
        }
        @Override public void save(SyncTrustStore.TrustedPeer peer) { inner.save(peer); }
        @Override public long saveTrustedPeer(SyncTrustStore.TrustedPeer peer) { return inner.saveTrustedPeer(peer); }
        @Override public boolean updateIfTrusted(
                SyncTrustStore.TrustedPeer peer, String expectedFp, long expectedGen) {
            Runnable hook = beforeUpdate;
            if (hook != null) hook.run();
            return inner.updateIfTrusted(peer, expectedFp, expectedGen);
        }
        @Override public boolean isTrusted(String deviceId, String fp, long gen) {
            return inner.isTrusted(deviceId, fp, gen);
        }
        @Override public void remove(String deviceId) { inner.remove(deviceId); }
        @Override public List<SyncTrustStore.TrustedPeer> list() { return inner.list(); }
    }

    private static void runJavaServer(String rootPath, String ctrlFile, String ackFile) throws Exception {
        File root = new File(rootPath);
        File importedDir = new File(root, "imp");
        File stagingDir = new File(root, "stg");
        importedDir.mkdirs();
        stagingDir.mkdirs();

        SyncHandshake.LocalIdentity srvId = makeIdentity("JAVA-INTEROP-SRV", "JavaPhoneSrv", "android");
        HookedStore store = new HookedStore();
        SyncTrustStore.PairingGate gate = new SyncTrustStore.PairingGate();
        AtomicReference<String> lastSafety = new AtomicReference<>("");
        AtomicBoolean holdNextOffer = new AtomicBoolean(false);
        AtomicReference<CountDownLatch> enteredLatch = new AtomicReference<>(new CountDownLatch(1));
        AtomicReference<CountDownLatch> releaseLatch = new AtomicReference<>(new CountDownLatch(1));
        AtomicBoolean delegateBusy = new AtomicBoolean(false);
        AtomicReference<String> revokeOnNextOfferTarget = new AtomicReference<>();
        AtomicReference<String> lastAbortedId = new AtomicReference<>("");
        AtomicReference<CountDownLatch> abortedLatch = new AtomicReference<>(new CountDownLatch(1));

        SyncTransferEngine.ReceiveDelegate delegate = new SyncTransferEngine.ReceiveDelegate() {
            @Override
            public SyncProtocol.TransferAccept onOffer(SyncProtocol.PeerInfo sender, SyncProtocol.TransferOffer offer) {
                if (holdNextOffer.compareAndSet(true, false)) {
                    enteredLatch.get().countDown();
                    try {
                        releaseLatch.get().await(15, TimeUnit.SECONDS);
                    } catch (InterruptedException ignored) {}
                }
                if (!delegateBusy.compareAndSet(false, true)) {
                    return new SyncProtocol.TransferAccept(
                            offer.transferId(), false, SyncProtocol.ERR_BUSY, SyncProtocol.POLICY_REPLACE, List.of());
                }
                String revokeTarget = revokeOnNextOfferTarget.getAndSet(null);
                if (revokeTarget != null && !revokeTarget.isEmpty()) {
                    try {
                        store.remove(revokeTarget);
                    } catch (Exception ignored) {}
                }
                File stageDir = resolveStageDir(stagingDir, offer.transferId());
                List<SyncProtocol.ResumePlan> plans = SyncTransferEngine.planResume(offer, stageDir, null);
                return new SyncProtocol.TransferAccept(
                        offer.transferId(), true, "", SyncProtocol.POLICY_REPLACE, plans);
            }

            @Override
            public void onTransferAborted(String transferId, Exception error) {
                delegateBusy.set(false);
                lastAbortedId.set(transferId == null ? "" : transferId);
                abortedLatch.get().countDown();
            }

            @Override
            public String onCommit(SyncProtocol.PeerInfo sender, SyncProtocol.TransferOffer offer, File staged)
                    throws Exception {
                try {
                    String savedId = canonicalTransferId(offer.transferId());
                    File dest = new File(importedDir, savedId);
                    if (dest.exists()) {
                        throw new IllegalStateException("Duplicate dest " + dest);
                    }
                    Files.move(staged.toPath(), dest.toPath());
                    return savedId;
                } finally {
                    delegateBusy.set(false);
                }
            }
        };

        SyncServer server = new SyncServer(
                srvId,
                store,
                gate,
                stagingDir,
                delegate,
                new SyncServer.Listener() {
                    @Override public void onPeerConnected(SyncProtocol.PeerInfo peer, String safetyCode) {
                        lastSafety.set(safetyCode);
                    }
                });
        server.start(0, true);
        int port = server.port();

        System.out.println("READY|" + port + "|" + srvId.deviceId());
        System.out.flush();

        // Background control-file responder while server handles connections
        Path ctrl = Path.of(ctrlFile);
        Path ack = Path.of(ackFile);
        while (true) {
            if (Files.isRegularFile(ctrl)) {
                String cmd = Files.readString(ctrl, StandardCharsets.UTF_8).trim();
                Files.deleteIfExists(ctrl);
                if (!cmd.isEmpty()) {
                    String[] parts = cmd.split("\\|", -1);
                    String reply;
                    switch (parts[0]) {
                        case "QUIT" -> {
                            server.close();
                            return;
                        }
                        case "OPEN_PIN" -> reply = gate.openPinWindow(300_000L);
                        case "OPEN_QR" -> {
                            String tok = gate.openQrWindow(300_000L);
                            reply = new SyncProtocol.QrPairingPayload(
                                    SyncProtocol.VERSION, "127.0.0.1", port,
                                    srvId.fingerprintHex(), tok, srvId.deviceId(), srvId.deviceName()
                            ).toUri();
                        }
                        case "LAST_SAFETY" -> reply = lastSafety.get();
                        case "HOLD_NEXT_OFFER" -> {
                            enteredLatch.set(new CountDownLatch(1));
                            releaseLatch.set(new CountDownLatch(1));
                            holdNextOffer.set(true);
                            reply = "OK";
                        }
                        case "WAIT_OFFER_ENTERED" -> {
                            boolean ok = enteredLatch.get().await(15, TimeUnit.SECONDS);
                            reply = ok ? "ENTERED" : "TIMEOUT";
                        }
                        case "RELEASE_HELD_OFFER" -> {
                            releaseLatch.get().countDown();
                            reply = "OK";
                        }
                        case "ENABLE_RACE_REMOVE" -> {
                            String targetPeer = parts[1];
                            store.beforeUpdate = () -> {
                                store.beforeUpdate = null;
                                store.remove(targetPeer);
                                server.disconnectPeer(targetPeer);
                            };
                            reply = "OK";
                        }
                        case "HAS_PEER" -> reply = store.find(parts[1]) == null ? "NO" : "YES";
                        case "REVOKE_ON_NEXT_OFFER" -> {
                            lastAbortedId.set("");
                            abortedLatch.set(new CountDownLatch(1));
                            revokeOnNextOfferTarget.set(parts[1]);
                            reply = "OK";
                        }
                        case "WAIT_ABORTED" -> {
                            boolean ok = abortedLatch.get().await(15, TimeUnit.SECONDS);
                            reply = (ok && parts[1].equals(lastAbortedId.get()))
                                    ? "ABORTED_MATCH"
                                    : ("MISMATCH:" + lastAbortedId.get());
                        }
                        case "IS_DELEGATE_BUSY" -> reply = delegateBusy.get() ? "YES" : "NO";
                        case "VERIFY_INGEST" -> {
                            File savedFile = new File(new File(importedDir, parts[1]), "scene.pkg");
                            MessageDigest md = MessageDigest.getInstance("SHA-256");
                            byte[] bytes = Files.readAllBytes(savedFile.toPath());
                            String actual = SyncCrypto.hexEncode(md.digest(bytes));
                            reply = actual.equals(parts[2]) ? "MATCH" : "MISMATCH";
                        }
                        default -> reply = "UNKNOWN";
                    }
                    Files.writeString(ack, reply, StandardCharsets.UTF_8);
                }
            }
            Thread.sleep(10);
        }
    }

    private static void runJavaClientSuite(
            String rootPath,
            int port,
            String serverDeviceId,
            String ctrlInPath,
            String ctrlOutPath) throws Exception {
        // Note: In Python orchestrator, Python forwards commands from JavaClientHarness stdout to SwiftServer stdin!
        //Wait: simpler is Python gives us direct stdin/stdout pipe on THIS process or ctrl files:
        // Wait: here ctrlInPath/ctrlOutPath isn't needed if Python bridges via a helper file OR if Java prints CMD:... on stdout and reads ACK:... on stdin!
        File root = new File(rootPath);
        SyncHandshake.LocalIdentity cliId = makeIdentity("JAVA-INTEROP-CLI", "JavaPhoneCli", "android");
        SyncTrustStore.InMemoryStore trust = new SyncTrustStore.InMemoryStore();
        BufferedReader stdin = new BufferedReader(new InputStreamReader(System.in, StandardCharsets.UTF_8));

        java.util.function.Function<String, String> cmd = c -> {
            try {
                System.out.println("CMD|" + c);
                System.out.flush();
                String line = stdin.readLine();
                if (line == null) throw new RuntimeException("EOF reading cmd reply");
                return line.trim();
            } catch (Exception e) {
                throw new RuntimeException(e);
            }
        };

        // 1. Legacy v1 CLIENT_HELLO -> SERVER_HELLO(version_mismatch)
        try (Socket sock = new Socket("127.0.0.1", port)) {
            sock.setSoTimeout(5000);
            SyncTransport tr = new SyncTransport(sock.getInputStream(), sock.getOutputStream());
            tr.exchangeMagic();
            byte[] v1Hello = new JSONObject()
                    .put("version", 1)
                    .put("ephemeralPub", java.util.Base64.getEncoder().encodeToString(
                            SyncCrypto.encodeX963(SyncCrypto.generateP256KeyPair().getPublic())))
                    .put("clientNonce", java.util.Base64.getEncoder().encodeToString(SyncCrypto.randomBytes(32)))
                    .toString().getBytes(StandardCharsets.UTF_8);
            tr.writePlainFrame(SyncProtocol.TYPE_CLIENT_HELLO, v1Hello);
            SyncTransport.Frame sh = tr.readPlainFrame(SyncProtocol.MAX_HANDSHAKE_FRAME);
            JSONObject d = sh.json();
            require(sh.type() == SyncProtocol.TYPE_SERVER_HELLO
                    && d.optInt("version", -1) == SyncProtocol.VERSION
                    && SyncProtocol.AUTH_STATUS_VERSION_MISMATCH.equals(d.optString("status")),
                    "v1 rejected cleanly by Swift");
        }

        // 2. SPAKE2 PIN: 4 disconnects after SERVER_HELLO + 5th valid PIN -> OK!
        String pin1 = cmd.apply("OPEN_PIN");
        SyncSpake2.Scalar dummyW = SyncSpake2.derivePasswordScalar("000000");
        for (int i = 0; i < 4; i++) {
            try (Socket sock = new Socket("127.0.0.1", port)) {
                sock.setSoTimeout(5000);
                SyncTransport tr = new SyncTransport(sock.getInputStream(), sock.getOutputStream());
                tr.exchangeMagic();
                byte[] ch = new JSONObject()
                        .put("version", SyncProtocol.VERSION)
                        .put("kex", SyncProtocol.KEX_SPAKE2_P256)
                        .put("pakePub", java.util.Base64.getEncoder().encodeToString(
                                SyncSpake2.makeClientShare(SyncSpake2.randomNonZeroScalar(), dummyW)))
                        .put("clientNonce", java.util.Base64.getEncoder().encodeToString(SyncCrypto.randomBytes(32)))
                        .toString().getBytes(StandardCharsets.UTF_8);
                tr.writePlainFrame(SyncProtocol.TYPE_CLIENT_HELLO, ch);
                SyncTransport.Frame sh = tr.readPlainFrame(SyncProtocol.MAX_HANDSHAKE_FRAME);
                require("ok".equals(sh.json().optString("status")), "probe ok");
            }
        }
        try (SyncHandshake.SyncSession s5 = SyncClient.connect(
                "127.0.0.1", port, cliId, SyncHandshake.ClientAuthConfig.pin(pin1), trust)) {
            String swiftSafety = cmd.apply("LAST_SAFETY");
            require(s5.safetyCode().equals(swiftSafety), "Safety code matches Swift");
            require(serverDeviceId.equals(s5.remotePeer().deviceId()), "Server deviceId");
            require(s5.remotePeer().maxOfferFrame() == SyncProtocol.MAX_OFFER_FRAME, "maxOfferFrame=16MiB");
        }

        // 3. Trusted reconnect & multi-file transfer Java -> Swift
        File smallDir = new File(root, "java-to-swift-small");
        new File(smallDir, "assets").mkdirs();
        Files.writeString(new File(smallDir, "project.json").toPath(),
                "{\"title\":\"JavaToSwift\",\"type\":\"scene\",\"file\":\"scene.pkg\"}");
        byte[] bin = SyncCrypto.randomBytes(300_000);
        Files.write(new File(smallDir, "scene.pkg").toPath(), bin);
        Files.writeString(new File(smallDir, "assets/info.txt").toPath(), "from-android-v2");
        SyncProtocol.TransferOffer smallOffer = SyncManifestBuilder.build(
                smallDir, SyncManifestBuilder.Metadata.local(""), () -> false, null);
        try (SyncHandshake.SyncSession s = SyncClient.connect(
                "127.0.0.1", port, cliId,
                SyncHandshake.ClientAuthConfig.trusted(serverDeviceId, null), trust)) {
            SyncProtocol.TransferResult res = SyncTransferEngine.sendDirectory(
                    s, smallDir, smallOffer, () -> false, null);
            require(res.ok() && !res.savedId().isEmpty(), "small Java->Swift committed");
            String sceneSha = smallOffer.files().stream()
                    .filter(f -> "scene.pkg".equals(f.path()))
                    .findFirst()
                    .orElseThrow()
                    .sha256();
            String match = cmd.apply("VERIFY_INGEST|" + res.savedId() + "|" + sceneSha);
            require("MATCH".equals(match), "Swift ingested bytes match");
        }

        // 4. 10,000-file (>1.1 MiB) offer Java -> Swift
        File largeDir = new File(root, "java-to-swift-10k");
        new File(largeDir, "many/sub").mkdirs();
        Files.writeString(new File(largeDir, "project.json").toPath(),
                "{\"title\":\"Java10k\",\"type\":\"scene\",\"file\":\"scene.pkg\"}");
        Files.write(new File(largeDir, "scene.pkg").toPath(), SyncCrypto.randomBytes(16_384));
        for (int i = 2; i < 10_000; i++) {
            Files.write(new File(largeDir, "many/sub/f_" + i + ".dat").toPath(), new byte[0]);
        }
        SyncProtocol.TransferOffer largeOffer = SyncManifestBuilder.build(
                largeDir, SyncManifestBuilder.Metadata.local(""), () -> false, null);
        require(largeOffer.files().size() == 10_000, "10k files");
        require(SyncProtocol.encodeOffer(largeOffer).length > SyncProtocol.MAX_ENCRYPTED_FRAME, ">1.1 MiB offer");
        try (SyncHandshake.SyncSession s = SyncClient.connect(
                "127.0.0.1", port, cliId,
                SyncHandshake.ClientAuthConfig.trusted(serverDeviceId, null), trust)) {
            SyncProtocol.TransferResult res = SyncTransferEngine.sendDirectory(
                    s, largeDir, largeOffer, () -> false, null);
            require(res.ok() && !res.savedId().isEmpty(), "10k Java->Swift committed");
        }

        // 5. Concurrent uppercase vs lowercase UUID alias on Swift server
        // -> second gets ERR_BUSY while first completes!
        String busyUpperId = UUID.randomUUID().toString().toUpperCase(Locale.ROOT);
        String busyLowerId = busyUpperId.toLowerCase(Locale.ROOT);
        SyncProtocol.TransferOffer busyOffer = new SyncProtocol.TransferOffer(
                busyUpperId,
                smallOffer.wallpaperId(),
                smallOffer.sourceKind(),
                smallOffer.title(),
                smallOffer.type(),
                smallOffer.contentRating(),
                smallOffer.description(),
                smallOffer.baked(),
                smallOffer.dependencyId(),
                smallOffer.totalBytes(),
                smallOffer.files(),
                smallOffer.userProperties());
        SyncProtocol.TransferOffer busyAliasOffer = new SyncProtocol.TransferOffer(
                busyLowerId,
                smallOffer.wallpaperId(),
                smallOffer.sourceKind(),
                smallOffer.title(),
                smallOffer.type(),
                smallOffer.contentRating(),
                smallOffer.description(),
                smallOffer.baked(),
                smallOffer.dependencyId(),
                smallOffer.totalBytes(),
                smallOffer.files(),
                smallOffer.userProperties());
        cmd.apply("HOLD_NEXT_OFFER");
        try (SyncHandshake.SyncSession s1 = SyncClient.connect(
                "127.0.0.1", port, cliId,
                SyncHandshake.ClientAuthConfig.trusted(serverDeviceId, null), trust);
             SyncHandshake.SyncSession s2 = SyncClient.connect(
                "127.0.0.1", port, cliId,
                SyncHandshake.ClientAuthConfig.trusted(serverDeviceId, null), trust)) {
            CountDownLatch s1Done = new CountDownLatch(1);
            AtomicReference<String> s1SavedId = new AtomicReference<>("");
            Thread t1 = new Thread(() -> {
                try {
                    SyncProtocol.TransferResult r = SyncTransferEngine.sendDirectory(
                            s1, smallDir, busyOffer, () -> false, null);
                    if (r.ok()) {
                        s1SavedId.set(r.savedId());
                    }
                } catch (Exception ignored) {
                } finally {
                    s1Done.countDown();
                }
            });
            t1.start();
            require("ENTERED".equals(cmd.apply("WAIT_OFFER_ENTERED")), "s1 entered Swift onOffer");
            boolean gotBusy = false;
            try {
                SyncTransferEngine.sendDirectory(s2, smallDir, busyAliasOffer, () -> false, null);
            } catch (SyncTransferEngine.SyncTransferException ste) {
                gotBusy = SyncProtocol.ERR_BUSY.equals(ste.errorCode());
            }
            cmd.apply("RELEASE_HELD_OFFER");
            require(s1Done.await(15, TimeUnit.SECONDS), "s1 finished");
            require(gotBusy && !s1SavedId.get().isEmpty(), "s2 got ERR_BUSY and s1 succeeded");
            String busySceneSha = smallOffer.files().stream()
                    .filter(f -> "scene.pkg".equals(f.path()))
                    .findFirst()
                    .orElseThrow()
                    .sha256();
            require("MATCH".equals(cmd.apply("VERIFY_INGEST|" + s1SavedId.get() + "|" + busySceneSha)),
                    "Swift concurrent transfer ingested intact");
        }

        // 6. Trust revocation on Swift server: remove -> trusted reconnect rejected, NOT resurrected!
        cmd.apply("REMOVE_PEER|" + cliId.deviceId());
        boolean revokedRejected = false;
        try (SyncHandshake.SyncSession unexpected = SyncClient.connect(
                "127.0.0.1", port, cliId,
                SyncHandshake.ClientAuthConfig.trusted(serverDeviceId, null), trust)) {
            throw new AssertionError("Expected revoked peer rejection, got session for "
                    + unexpected.remotePeer().deviceId());
        } catch (SyncHandshake.AuthException authEx) {
            revokedRejected = SyncProtocol.AUTH_STATUS_PIN_REQUIRED.equals(authEx.status());
        }
        require(revokedRejected && "NO".equals(cmd.apply("HAS_PEER|" + cliId.deviceId())),
                "Swift server rejected & did not resurrect revoked peer");

        // 7. QR pairing URI from Swift -> Java client
        String qrUri = cmd.apply("OPEN_QR");
        SyncProtocol.QrPairingPayload qr = SyncProtocol.QrPairingPayload.parseUri(qrUri);
        try (SyncHandshake.SyncSession sQr = SyncClient.connect(
                "127.0.0.1", qr.port(), cliId,
                SyncHandshake.ClientAuthConfig.qr(qr.token(), qr.fingerprintHex()), trust)) {
            require(sQr.safetyCode().equals(cmd.apply("LAST_SAFETY")), "QR safety match");
        }

        // 8. 5 disconnects after SERVER_HELLO -> 6th rejected / locked out
        cmd.apply("OPEN_PIN");
        int okCount = 0;
        for (int i = 0; i < 8; i++) {
            try (Socket sock = new Socket("127.0.0.1", port)) {
                sock.setSoTimeout(5000);
                SyncTransport tr = new SyncTransport(sock.getInputStream(), sock.getOutputStream());
                tr.exchangeMagic();
                byte[] ch = new JSONObject()
                        .put("version", SyncProtocol.VERSION)
                        .put("kex", SyncProtocol.KEX_SPAKE2_P256)
                        .put("pakePub", java.util.Base64.getEncoder().encodeToString(
                                SyncSpake2.makeClientShare(SyncSpake2.randomNonZeroScalar(), dummyW)))
                        .put("clientNonce", java.util.Base64.getEncoder().encodeToString(SyncCrypto.randomBytes(32)))
                        .toString().getBytes(StandardCharsets.UTF_8);
                tr.writePlainFrame(SyncProtocol.TYPE_CLIENT_HELLO, ch);
                SyncTransport.Frame sh = tr.readPlainFrame(SyncProtocol.MAX_HANDSHAKE_FRAME);
                if ("ok".equals(sh.json().optString("status"))) {
                    okCount++;
                }
            } catch (Exception ignored) {}
        }
        require(okCount == 5, "Expected 5 ok SERVER_HELLOs before lockout, got " + okCount);

        System.out.println("JAVA_CLIENT_SUITE=OK");
        System.out.flush();
    }
}
'''


def find_java_tool(name: str) -> str:
    candidates = []
    if "JAVA_HOME" in os.environ:
        candidates.append(Path(os.environ["JAVA_HOME"]) / "bin" / name)
    candidates.extend([
        Path("/opt/homebrew/opt/openjdk@21/bin") / name,
        Path("/opt/homebrew/opt/openjdk@17/bin") / name,
        Path("/usr/local/opt/openjdk@21/bin") / name,
    ])
    for c in candidates:
        if c.is_file():
            return str(c)
    found = shutil.which(name)
    if found:
        return found
    raise RuntimeError(f"Could not find {name} tool (set JAVA_HOME or install openjdk@21)")


def find_json_jar() -> str:
    gradle_cache = Path.home() / ".gradle/caches"
    if gradle_cache.is_dir():
        matches = sorted(gradle_cache.rglob("json-*.jar"))
        for m in matches:
            if not m.name.endswith("-sources.jar") and not m.name.endswith("-javadoc.jar"):
                return str(m)
    raise RuntimeError("Could not locate org.json jar under ~/.gradle/caches; pass --json-jar")


def main() -> int:
    root = Path(__file__).resolve().parents[2]
    parser = argparse.ArgumentParser()
    parser.add_argument(
        "--android-root",
        default=str(root.parent / "MirageMobile"),
        help="Path to MirageMobile repository/worktree root",
    )
    parser.add_argument("--json-jar", default=None, help="Path to org.json jar")
    args = parser.parse_args()

    android_root = Path(args.android_root).resolve()
    javac_bin = find_java_tool("javac")
    java_bin = find_java_tool("java")
    json_jar = args.json_jar or find_json_jar()

    swift_services = root / "Mirage/Mirage Wallpaper/Services"
    swift_sources = [
        swift_services / "PathContainment.swift",
        swift_services / "MobileSocketIO.swift",
        swift_services / "MirageSyncProtocol.swift",
        swift_services / "MirageSyncCrypto.swift",
        swift_services / "MirageSyncSPAKE2.swift",
        swift_services / "MirageSyncTrustStore.swift",
        swift_services / "MirageSyncResumeStore.swift",
        swift_services / "MirageSyncTransport.swift",
        swift_services / "MirageSyncHandshake.swift",
        swift_services / "MirageSyncManifestBuilder.swift",
        swift_services / "MirageSyncTransferEngine.swift",
        swift_services / "MirageSyncConnection.swift",
        swift_services / "MirageSyncLibraryIngestor.swift",
    ]
    java_sync_dir = android_root / "app/src/main/java/cn/mirage/mobilehelper/sync"
    java_sources = [
        android_root / "steam-core/src/main/java/cn/mirage/steam/JsonSanitizer.java",
        *sorted(java_sync_dir.glob("*.java")),
    ]

    with tempfile.TemporaryDirectory(prefix="mirage-sync-interop-") as tmp:
        tmp_dir = Path(tmp)
        swift_main = tmp_dir / "SwiftInteropHarness.swift"
        swift_main.write_text(SWIFT_HARNESS, encoding="utf-8")
        swift_bin = tmp_dir / "swift_interop"

        subprocess.run(
            [
                "swiftc",
                "-strict-concurrency=complete",
                "-warnings-as-errors",
                *[str(p) for p in swift_sources],
                str(swift_main),
                "-o",
                str(swift_bin),
            ],
            check=True,
        )

        java_classes = tmp_dir / "classes"
        java_classes.mkdir(parents=True, exist_ok=True)
        java_main = tmp_dir / "JavaInteropHarness.java"
        java_main.write_text(JAVA_HARNESS, encoding="utf-8")

        subprocess.run(
            [
                javac_bin,
                "--release",
                "17",
                "-Xlint:all,-serial",
                "-Werror",
                "-cp",
                json_jar,
                "-d",
                str(java_classes),
                *[str(p) for p in java_sources],
                str(java_main),
            ],
            check=True,
        )

        cp = f"{java_classes}{os.pathsep}{json_jar}"

        # Phase 1: Cross-language SPAKE2 scalar & manifestFingerprint parity
        sample_dir = tmp_dir / "sample-wp"
        (sample_dir / "nested").mkdir(parents=True, exist_ok=True)
        (sample_dir / "project.json").write_text(
            '{"title":"Parity","type":"video","file":"v.mp4"}', encoding="utf-8"
        )
        (sample_dir / "v.mp4").write_bytes(b"video-bytes-123456")
        (sample_dir / "nested/extra.txt").write_bytes(b"extra-bytes")
        tid = "11111111-2222-4333-8444-555555555555"

        swift_fp_out = subprocess.check_output(
            [str(swift_bin), "manifest-fp", str(sample_dir), tid], text=True
        ).strip().splitlines()
        java_fp_out = subprocess.check_output(
            [java_bin, "-cp", cp, "JavaInteropHarness", "spake2-check", str(sample_dir), tid],
            text=True,
        ).strip().splitlines()
        assert swift_fp_out == java_fp_out, f"Parity mismatch:\nSwift={swift_fp_out}\nJava={java_fp_out}"
        print("Phase 1 (RFC 9382 Java SPAKE2 + cross-language fingerprint/PBKDF2 parity): ok")

        # Phase 2: Java SyncServer <-> Swift MirageSyncClient
        java_srv_root = tmp_dir / "java-srv-root"
        java_srv_root.mkdir(parents=True, exist_ok=True)
        ctrl_file = tmp_dir / "java_srv.ctrl"
        ack_file = tmp_dir / "java_srv.ack"
        java_srv_proc = subprocess.Popen(
            [
                java_bin,
                "-cp",
                cp,
                "JavaInteropHarness",
                "java-server",
                str(java_srv_root),
                str(ctrl_file),
                str(ack_file),
            ],
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            text=True,
        )
        try:
            ready_line = java_srv_proc.stdout.readline().strip()
            assert ready_line.startswith("READY|"), f"Java server failed to start: {ready_line}"
            _, port_str, srv_dev_id = ready_line.split("|", 2)
            swift_cli_root = tmp_dir / "swift-cli-root"
            swift_cli_root.mkdir(parents=True, exist_ok=True)
            cli_out = subprocess.check_output(
                [
                    str(swift_bin),
                    "swift-client-suite",
                    str(swift_cli_root),
                    port_str,
                    srv_dev_id,
                    str(ctrl_file),
                    str(ack_file),
                ],
                text=True,
            )
            assert "SWIFT_CLIENT_SUITE=OK" in cli_out, cli_out
            ctrl_file.write_text("QUIT", encoding="utf-8")
            java_srv_proc.wait(timeout=10)
        finally:
            if java_srv_proc.poll() is None:
                java_srv_proc.kill()
        print("Phase 2 (Swift client <-> Java server end-to-end TCP suite): ok")

        # Phase 3: Swift MirageSyncServer <-> Java SyncClient
        swift_srv_root = tmp_dir / "swift-srv-root"
        swift_srv_proc = subprocess.Popen(
            [str(swift_bin), "swift-server", str(swift_srv_root)],
            stdin=subprocess.PIPE,
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            text=True,
        )
        try:
            ready_line = swift_srv_proc.stdout.readline().strip()
            assert ready_line.startswith("READY|"), f"Swift server failed to start: {ready_line}"
            _, port_str, srv_dev_id = ready_line.split("|", 2)
            java_cli_root = tmp_dir / "java-cli-root"
            java_cli_root.mkdir(parents=True, exist_ok=True)
            java_cli_proc = subprocess.Popen(
                [
                    java_bin,
                    "-cp",
                    cp,
                    "JavaInteropHarness",
                    "java-client-suite",
                    str(java_cli_root),
                    port_str,
                    srv_dev_id,
                    "unused",
                    "unused",
                ],
                stdin=subprocess.PIPE,
                stdout=subprocess.PIPE,
                stderr=subprocess.PIPE,
                text=True,
            )
            try:
                saw_ok = False
                while True:
                    line = java_cli_proc.stdout.readline()
                    if not line:
                        break
                    s = line.strip()
                    if s.startswith("CMD|"):
                        c = s[4:]
                        swift_srv_proc.stdin.write(c + "\n")
                        swift_srv_proc.stdin.flush()
                        reply = swift_srv_proc.stdout.readline()
                        java_cli_proc.stdin.write(reply)
                        java_cli_proc.stdin.flush()
                    elif s == "JAVA_CLIENT_SUITE=OK":
                        saw_ok = True
                        break
                rc = java_cli_proc.wait(timeout=15)
                if rc != 0 or not saw_ok:
                    err = java_cli_proc.stderr.read()
                    raise RuntimeError(f"Java client suite failed rc={rc} ok={saw_ok}: {err}")
            finally:
                if java_cli_proc.poll() is None:
                    java_cli_proc.kill()
            swift_srv_proc.stdin.write("QUIT\n")
            swift_srv_proc.stdin.flush()
            swift_srv_proc.wait(timeout=10)
        finally:
            if swift_srv_proc.poll() is None:
                swift_srv_proc.kill()
        print("Phase 3 (Java client <-> Swift server end-to-end TCP suite): ok")

    print("MirageSyncInterop: all cross-language tests ok")
    return 0


if __name__ == "__main__":
    sys.exit(main())
