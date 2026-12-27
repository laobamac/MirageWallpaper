//
//  Mirage Wallpaper
//
//  Copyright © 2026 王孝慈. All rights reserved.
//

import Combine
import CryptoKit
import Darwin
import Foundation
import Network

/// Manages Mirage Sync Protocol v2 (`MRGSYNC1`) peer discovery via Bonjour (`_mirage-sync._tcp.`),
/// persistent identity & trust storage, pairing PIN/QR sessions, and bidirectional original
/// `video` / `scene` / `web` transfers.
final class MirageSyncService: NSObject, ObservableObject, @unchecked Sendable {
    @Published private(set) var discoveredPeers: [MirageSyncDiscoveredPeer] = []
    @Published private(set) var trustedPeers: [MirageSyncTrustedPeer] = []
    @Published private(set) var verifiedOnlinePeers: [String: MirageSyncDiscoveredPeer] = [:]
    @Published private(set) var isProbingSavedPeers = false
    @Published private(set) var activePIN: String?
    @Published private(set) var activeQRURI: String?
    @Published private(set) var localAddresses: [String] = []
    @Published private(set) var listenPort: UInt16 = 0
    @Published private(set) var isRunning = false
    @Published var errorMessage: String?

    private struct StoredIdentityMeta: Codable {
        let deviceID: String

        private enum CodingKeys: String, CodingKey {
            case deviceID = "deviceId"
        }
    }

    private final class OutgoingTransferHandle: @unchecked Sendable {
        let peerDeviceID: String
        private let lock = NSLock()
        private var resolvedPeerDeviceID: String
        private var cancelled = false
        private var session: MirageSyncSession?

        init(peerDeviceID: String) {
            self.peerDeviceID = peerDeviceID
            self.resolvedPeerDeviceID = peerDeviceID
        }

        var isCancelled: Bool {
            lock.withLock { cancelled }
        }

        func matches(peerDeviceID: String) -> Bool {
            lock.withLock {
                !peerDeviceID.isEmpty
                    && (self.peerDeviceID == peerDeviceID || self.resolvedPeerDeviceID == peerDeviceID)
            }
        }

        func attach(session: MirageSyncSession) throws {
            let shouldCancel = lock.withLock { () -> Bool in
                self.resolvedPeerDeviceID = session.remotePeer.deviceID
                if cancelled { return true }
                self.session = session
                return false
            }
            if shouldCancel {
                session.cancel()
                session.close()
                throw MirageSyncError.cancelled
            }
        }

        func cancel() {
            let activeSession = lock.withLock { () -> MirageSyncSession? in
                cancelled = true
                return session
            }
            activeSession?.cancel()
        }
    }

    private let supportDir: URL
    private let metadataURL: URL
    private let keyURL: URL
    private let stagingDir: URL
    private let trustStore: MirageSyncFileTrustStore
    private let resumeStore: MirageSyncResumeStore
    private let pairingGate = MirageSyncPairingGate()

    private let stateLock = NSLock()
    private let transferQueue = DispatchQueue(
        label: "cn.laobamac.Mirage.peer-sync-transfer",
        qos: .userInitiated,
        attributes: .concurrent
    )
    private let probeQueue = DispatchQueue(
        label: "cn.laobamac.Mirage.peer-sync-probe",
        qos: .utility,
        attributes: .concurrent
    )

    private var localIdentity: MirageSyncLocalIdentity?
    private var server: MirageSyncServer?
    private var publisher: NetService?
    private var browser: NetServiceBrowser?
    private var pendingResolveServices: [String: NetService] = [:]
    private var resolvedByServiceName: [String: MirageSyncDiscoveredPeer] = [:]
    private var activeIncomingProgressIDs: [String: UUID] = [:]
    private var activeOutgoingTransfers: [UUID: OutgoingTransferHandle] = [:]
    private var probeEpoch: UInt64 = 0
    private var probeInFlight = false
    private var probingDeviceIDs: [String: UInt64] = [:]
    private var lastInboundProbeAt: [String: TimeInterval] = [:]
    private var pendingProbeWorkItem: DispatchWorkItem?
    private var pairingTimer: Timer?
    private var activeQRToken: String?
    private var pathMonitor: NWPathMonitor?
    private let networkMonitorQueue = DispatchQueue(label: "cn.laobamac.Mirage.peer-sync-netmon")

    override init() {
        let support = FileManager.default.urls(
            for: .applicationSupportDirectory,
            in: .userDomainMask
        ).first ?? FileManager.default.homeDirectoryForCurrentUser
        supportDir = support
            .appending(path: "Mirage", directoryHint: .isDirectory)
            .appending(path: "PeerSync", directoryHint: .isDirectory)
        metadataURL = supportDir.appending(path: "identity.json", directoryHint: .notDirectory)
        keyURL = supportDir.appending(path: "identity-key.bin", directoryHint: .notDirectory)
        stagingDir = supportDir.appending(path: "staging", directoryHint: .isDirectory)
        trustStore = MirageSyncFileTrustStore(
            fileURL: supportDir.appending(path: "trusted-peers.json", directoryHint: .notDirectory)
        )
        resumeStore = MirageSyncResumeStore(
            fileURL: supportDir.appending(path: "pending-transfers.json", directoryHint: .notDirectory)
        )
        super.init()
        trustedPeers = trustStore.list()
    }

    var trustedIDs: Set<String> {
        Set(trustedPeers.map(\.deviceID))
    }

    var onlineTrustedPeers: [MirageSyncDiscoveredPeer] {
        MirageSyncPeerFilter.onlineTrustedPeers(
            discovered: discoveredPeers,
            verifiedSaved: Array(verifiedOnlinePeers.values),
            trusted: trustedPeers
        )
    }

    var onlineTrustedIDs: Set<String> {
        Set(onlineTrustedPeers.map(\.deviceID))
    }

    var hasOnlineTrustedPeer: Bool {
        !onlineTrustedPeers.isEmpty
    }

    func refreshSavedPeerReachability(force: Bool = false) {
        DispatchQueue.main.async { [weak self] in
            self?.refreshSavedPeerReachabilityOnMain(force: force)
        }
    }

    // MARK: - Lifecycle & Pairing

    func start() {
        DispatchQueue.main.async { [weak self] in
            self?.startOnMain()
        }
    }

    func stop() {
        DispatchQueue.main.async { [weak self] in
            self?.stopOnMain()
        }
    }

    func beginPairing() {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            if !self.isRunning {
                self.startOnMain()
            }
            guard self.isRunning, let identity = self.stateLock.withLock({ self.localIdentity }) else { return }
            let ttlMs: UInt64 = 5 * 60 * 1000
            let pin = self.pairingGate.openPINWindow(ttlMs: ttlMs)
            let qrToken = self.pairingGate.openQRWindow(ttlMs: ttlMs)
            let addresses = Self.activeIPv4Addresses()
            self.localAddresses = addresses
            self.activePIN = pin
            self.activeQRToken = qrToken
            self.updateActiveQRURIOnMain(addresses: addresses, qrToken: qrToken, identity: identity)
            self.pairingTimer?.invalidate()
            self.pairingTimer = Timer.scheduledTimer(withTimeInterval: 300, repeats: false) { [weak self] _ in
                self?.cancelPairing()
            }
        }
    }

    func cancelPairing() {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.pairingTimer?.invalidate()
            self.pairingTimer = nil
            self.pairingGate.closePairingWindows()
            self.activePIN = nil
            self.activeQRToken = nil
            self.activeQRURI = nil
        }
    }

    func pairWithPeer(
        host: String,
        port: UInt16,
        pin: String,
        completion: @escaping @MainActor @Sendable (Result<MirageSyncTrustedPeer, Error>) -> Void
    ) {
        let cleanPIN = pin.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanPIN.isEmpty else {
            Task { @MainActor in
                let error = MirageSyncError.authRejected(
                    status: MirageSyncProtocol.AuthStatus.failed.rawValue,
                    message: L("请输入 6 位配对 PIN")
                )
                completion(.failure(error))
            }
            return
        }
        transferQueue.async { [weak self] in
            guard let self else { return }
            do {
                let identity = try self.loadOrCreateIdentity()
                let session = try MirageSyncClient.connect(
                    host: host,
                    port: port,
                    local: identity,
                    auth: .pin(cleanPIN),
                    trustStore: self.trustStore
                )
                let remote = session.remotePeer
                session.close()
                let trimmedHost = host.trimmingCharacters(in: .whitespacesAndNewlines)
                let trusted = self.trustStore.find(deviceID: remote.deviceID) ?? MirageSyncTrustedPeer(
                    deviceID: remote.deviceID,
                    deviceName: remote.deviceName,
                    platform: remote.platform,
                    fingerprintHex: remote.fingerprintHex,
                    pairedAtMs: Int64(Date().timeIntervalSince1970 * 1000),
                    lastHost: trimmedHost,
                    lastPort: port,
                    capabilities: remote.capabilities
                )
                Task { @MainActor in
                    self.refreshTrustedPeersOnMain()
                    if self.isRunning,
                       let saved = self.trustStore.find(deviceID: remote.deviceID),
                       !saved.lastHost.isEmpty,
                       saved.lastPort > 0,
                       saved.lastHost == trimmedHost,
                       saved.lastPort == port,
                       !self.discoveredPeers.contains(where: { $0.deviceID == saved.deviceID }) {
                        self.verifiedOnlinePeers[saved.deviceID] = MirageSyncDiscoveredPeer(
                            serviceName: "saved-\(saved.deviceID)",
                            deviceID: saved.deviceID,
                            name: saved.deviceName,
                            platform: saved.platform,
                            capabilities: saved.capabilities,
                            host: saved.lastHost,
                            port: saved.lastPort
                        )
                    }
                    completion(.success(trusted))
                }
            } catch {
                Task { @MainActor in
                    completion(.failure(error))
                }
            }
        }
    }

    func removeTrustedPeer(id: String) {
        let (invalidatedEpoch, interruptedProbe) = invalidateProbes()
        try? trustStore.remove(deviceID: id)
        server?.disconnectPeer(deviceID: id)
        cancelOutgoingTransfers(forPeerDeviceID: id)
        resumeStore.removePeer(peerID: id)
        MirageSyncLibraryIngestor.synchronizeRevocationBoundary()
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            MobileTransferQueue.shared.prunePeer(deviceID: id)
            self.verifiedOnlinePeers.removeValue(forKey: id)
            self.lastInboundProbeAt.removeValue(forKey: id)
            let activeEpoch = self.currentProbeEpoch()
            self.probingDeviceIDs = self.probingDeviceIDs.filter { $0.key != id && $0.value == activeEpoch }
            self.refreshTrustedPeersOnMain()
            if activeEpoch == invalidatedEpoch {
                self.isProbingSavedPeers = false
                if interruptedProbe && self.isRunning {
                    self.refreshSavedPeerReachabilityOnMain(force: false)
                }
            }
        }
    }

    func cancelOutgoingTransfer(id: UUID) {
        let handle = stateLock.withLock { activeOutgoingTransfers[id] }
        handle?.cancel()
    }

    private func cancelOutgoingTransfers(forPeerDeviceID deviceID: String) {
        let handles = stateLock.withLock {
            activeOutgoingTransfers.values.filter { $0.matches(peerDeviceID: deviceID) }
        }
        for handle in handles {
            handle.cancel()
        }
    }

    private func cancelAllOutgoingTransfers() {
        let handles = stateLock.withLock {
            Array(activeOutgoingTransfers.values)
        }
        for handle in handles {
            handle.cancel()
        }
    }

    private func isPeerStillTrusted(_ peer: MirageSyncPeerInfo) -> Bool {
        guard let known = trustStore.find(deviceID: peer.deviceID) else {
            return false
        }
        return MirageSyncCrypto.constantTimeEquals(known.fingerprintHex, peer.fingerprintHex)
    }

    // MARK: - Transfers

    func send(
        wallpaper: WEWallpaper,
        to peer: MirageSyncDiscoveredPeer,
        completion: (@MainActor @Sendable (Result<Void, Error>) -> Void)? = nil
    ) {
        let enqueueOnMain: @MainActor () -> Void = { [weak self] in
            guard let self else { return }
            let status = MobileTransferQueue.shared.enqueuePeerSync(
                wallpaper: wallpaper,
                to: peer,
                service: self,
                completion: completion
            )
            if status == .duplicate {
                completion?(.success(()))
            }
        }
        if Thread.isMainThread {
            MainActor.assumeIsolated(enqueueOnMain)
        } else {
            Task { @MainActor in enqueueOnMain() }
        }
    }

    func performQueuedSend(
        wallpaper: WEWallpaper,
        to peer: MirageSyncDiscoveredPeer,
        completion: (@MainActor @Sendable (Result<Void, Error>) -> Void)? = nil
    ) {
        let resolvedPeer: MirageSyncDiscoveredPeer
        if !peer.deviceID.isEmpty,
           let livePeer = onlineTrustedPeers.first(where: { $0.deviceID == peer.deviceID }) {
            resolvedPeer = livePeer
        } else {
            resolvedPeer = peer
        }
        let progressID = MobileTransferProgressModel.shared.start(
            wallpaperTitle: wallpaper.project.title,
            deviceName: resolvedPeer.name,
            initialPhase: .preparing
        )

        let syncType: MirageSyncProtocol.WallpaperType?
        switch wallpaper.kind {
        case .image: syncType = .image
        case .video: syncType = .video
        case .scene: syncType = .scene
        case .web: syncType = .web
        case .unsupported: syncType = nil
        }

        guard wallpaper.isValid, let syncType else {
            let error = MirageSyncError.invalidManifest(L("此壁纸类型暂不支持原版互传。"))
            MobileTransferProgressModel.shared.fail(id: progressID, message: error.localizedDescription)
            if let completion {
                Task { @MainActor in completion(.failure(error)) }
            }
            return
        }

        guard resolvedPeer.hasCapability(syncType.requiredCapability) else {
            let error = MirageSyncError.transferFailed(
                code: MirageSyncProtocol.ErrorCode.unsupportedType.rawValue,
                message: L("目标设备不支持直接运行此类型的原版壁纸。")
            )
            MobileTransferProgressModel.shared.fail(id: progressID, message: error.localizedDescription)
            if let completion {
                Task { @MainActor in completion(.failure(error)) }
            }
            return
        }

        let isWorkshopDir = WallpaperLibrary.shared.isWorkshopSource(wallpaper)
        let explicitWorkshopID = wallpaper.project.workshopid?.rawValue ?? ""
        let folderWorkshopID = isWorkshopDir ? wallpaper.wallpaperDirectory.lastPathComponent : ""
        let candidateWorkshopID = MirageSyncLibraryIngestor.isValidWorkshopID(explicitWorkshopID)
            ? explicitWorkshopID
            : folderWorkshopID
        let sourceKind: MirageSyncProtocol.SourceKind =
            MirageSyncLibraryIngestor.isValidWorkshopID(candidateWorkshopID)
            ? .workshop
            : .local

        let handle = OutgoingTransferHandle(peerDeviceID: resolvedPeer.deviceID)
        stateLock.withLock {
            activeOutgoingTransfers[progressID] = handle
        }
        MobileTransferProgressModel.shared.setCancelHandler(id: progressID) { [weak self] in
            self?.cancelOutgoingTransfer(id: progressID)
        }

        transferQueue.async { [weak self] in
            guard let self else { return }
            var tempExportDir: URL?
            var acquiredTransferID: String?
            var releaseOutcome: MirageSyncResumeStore.ReleaseOutcome = .keepForResume
            var didStartConnect = false
            var connectedToPeer = false
            defer {
                if let acquiredTransferID {
                    self.resumeStore.releaseTransferID(acquiredTransferID, outcome: releaseOutcome)
                }
                self.stateLock.withLock {
                    _ = self.activeOutgoingTransfers.removeValue(forKey: progressID)
                }
                MobileTransferProgressModel.shared.setCancelHandler(id: progressID, handler: nil)
                if let tempExportDir {
                    try? FileManager.default.removeItem(at: tempExportDir)
                }
            }
            do {
                if handle.isCancelled {
                    throw MirageSyncError.cancelled
                }
                let identity = try self.loadOrCreateIdentity()
                let sourceDirectory: URL
                if wallpaper.isPreset && wallpaper.presetStatus == .resolved {
                    let temp = self.stagingDir.appending(
                        path: "preset-\(UUID().uuidString)",
                        directoryHint: .isDirectory
                    )
                    tempExportDir = temp
                    try Self.materializePresetWallpaper(wallpaper, to: temp)
                    sourceDirectory = temp
                } else {
                    sourceDirectory = wallpaper.wallpaperDirectory
                }

                let metadata = MirageSyncManifestBuilder.Metadata(
                    transferID: UUID().uuidString,
                    wallpaperID: sourceKind == .workshop ? candidateWorkshopID : "",
                    sourceKind: sourceKind,
                    contentRating: wallpaper.project.contentrating ?? "Unknown",
                    description: wallpaper.project.description ?? "",
                    baked: wallpaper.project.mirageBake != nil,
                    dependencyID: "",
                    titleOverride: wallpaper.project.title
                )
                let builtOffer = try MirageSyncManifestBuilder.build(
                    directory: sourceDirectory,
                    metadata: metadata,
                    isCancelled: { handle.isCancelled },
                    onProgress: { hashed, total, _ in
                        MobileTransferProgressModel.shared.updatePreparation(
                            id: progressID,
                            completedBytes: hashed,
                            totalBytes: total
                        )
                    }
                )
                let manifestFingerprint = MirageSyncCrypto.manifestFingerprint(for: builtOffer)
                let peerKey = resolvedPeer.deviceID.isEmpty ? "\(resolvedPeer.host):\(resolvedPeer.port)" : resolvedPeer.deviceID
                let transferID: String
                switch self.resumeStore.acquireTransferID(
                    peerID: peerKey,
                    sourceKey: wallpaper.id,
                    manifestFingerprint: manifestFingerprint
                ) {
                case .acquired(let id):
                    transferID = id
                case .alreadyInFlight:
                    throw MirageSyncError.transferFailed(
                        code: MirageSyncProtocol.ErrorCode.busy.rawValue,
                        message: ""
                    )
                }
                acquiredTransferID = transferID
                let offer = builtOffer.withTransferID(transferID)

                MobileTransferProgressModel.shared.waitForDevice(id: progressID)
                didStartConnect = true
                let session = try MirageSyncClient.connect(
                    host: resolvedPeer.host,
                    port: resolvedPeer.port,
                    local: identity,
                    auth: .trusted(expectedServerDeviceID: resolvedPeer.deviceID.isEmpty ? nil : resolvedPeer.deviceID),
                    trustStore: self.trustStore,
                    isCancelled: { handle.isCancelled }
                )
                connectedToPeer = true
                defer { session.close() }
                try handle.attach(session: session)
                guard self.trustStore.isTrusted(
                    deviceID: session.remotePeer.deviceID,
                    fingerprintHex: session.remotePeer.fingerprintHex,
                    generation: session.trustGeneration
                ) else {
                    throw MirageSyncError.authRejected(
                        status: MirageSyncProtocol.AuthStatus.failed.rawValue,
                        message: L("该设备已从信任列表中移除。")
                    )
                }

                try MirageSyncTransferEngine.sendDirectory(
                    session: session,
                    directory: sourceDirectory,
                    offer: offer,
                    isCancelled: {
                        handle.isCancelled || !self.trustStore.isTrusted(
                            deviceID: session.remotePeer.deviceID,
                            fingerprintHex: session.remotePeer.fingerprintHex,
                            generation: session.trustGeneration
                        )
                    },
                    onProgress: { sent, total, _ in
                        MobileTransferProgressModel.shared.updateUpload(
                            id: progressID,
                            completedBytes: sent,
                            totalBytes: total
                        )
                    }
                )
                releaseOutcome = .completed
                MobileTransferProgressModel.shared.complete(id: progressID)
                if let completion {
                    Task { @MainActor in completion(.success(())) }
                }
            } catch {
                if !resolvedPeer.deviceID.isEmpty,
                   MirageSyncPeerFilter.shouldEvictVerifiedPeer(
                       for: error,
                       didStartConnect: didStartConnect,
                       connectedToPeer: connectedToPeer
                   ) {
                    let evictID = resolvedPeer.deviceID
                    let failedHost = resolvedPeer.host
                    let failedPort = resolvedPeer.port
                    DispatchQueue.main.async { [weak self] in
                        guard let self else { return }
                        MobileTransferQueue.shared.prunePeer(deviceID: evictID)
                        guard let current = self.verifiedOnlinePeers[evictID],
                              current.host == failedHost,
                              current.port == failedPort else {
                            return
                        }
                        self.verifiedOnlinePeers.removeValue(forKey: evictID)
                    }
                }
                if acquiredTransferID != nil {
                    if case MirageSyncError.cancelled = error {
                        releaseOutcome = .aborted
                    } else if case MirageSyncError.transferFailed(let code, _) = error,
                              code == MirageSyncProtocol.ErrorCode.checksumMismatch.rawValue
                                || code == MirageSyncProtocol.ErrorCode.userDeclined.rawValue
                                || code == MirageSyncProtocol.ErrorCode.invalidManifest.rawValue
                                || code == MirageSyncProtocol.ErrorCode.unsupportedType.rawValue {
                        releaseOutcome = .aborted
                    }
                }
                if case MirageSyncError.cancelled = error {
                    MobileTransferProgressModel.shared.dismiss(id: progressID)
                } else {
                    MobileTransferProgressModel.shared.fail(id: progressID, message: error.localizedDescription)
                }
                if let completion {
                    Task { @MainActor in completion(.failure(error)) }
                }
            }
        }
    }

    // MARK: - Internal Implementation

    private func startOnMain() {
        guard !isRunning else { return }
        do {
            let identity = try loadOrCreateIdentity()
            MirageSyncLibraryIngestor.cleanupAbandonedStages(in: stagingDir)
            try FileManager.default.createDirectory(at: stagingDir, withIntermediateDirectories: true)

            let handlers = MirageSyncServer.Handlers(
                onPeerConnected: { [weak self] peer, _ in
                    guard let self else { return }
                    DispatchQueue.main.async {
                        self.refreshTrustedPeersOnMain()
                        self.probeSavedPeerIfNeededOnMain(deviceID: peer.deviceID)
                    }
                },
                onTransferProgress: { [weak self] transferID, received, total, _ in
                    guard let self else { return }
                    let canonicalID = MirageSyncProtocol.canonicalTransferID(transferID)
                    let jobID = self.stateLock.withLock { self.activeIncomingProgressIDs[canonicalID] }
                    if let jobID {
                        MobileTransferProgressModel.shared.updateReceiving(
                            id: jobID,
                            completedBytes: received,
                            totalBytes: total
                        )
                    }
                },
                onEvent: { message in
                    MirageLogService.shared.append(message, source: "mirage-sync")
                }
            )
            let created = MirageSyncServer(
                identity: identity,
                trustStore: trustStore,
                pairingGate: pairingGate,
                stagingRoot: stagingDir,
                delegate: self,
                handlers: handlers
            )

            do {
                try created.start(port: MirageSyncProtocol.defaultPort, loopbackOnly: false)
            } catch {
                try created.start(port: 0, loopbackOnly: false)
            }

            let port = created.boundPort
            server = created
            listenPort = port
            localAddresses = Self.activeIPv4Addresses()
            isRunning = true

            restartBonjourOnMain(identity: identity, port: port)
            startNetworkMonitorOnMain()
            scheduleSavedPeerReachabilityProbeOnMain(delay: 1.2, force: true)
        } catch {
            stopOnMain()
            errorMessage = error.localizedDescription
            MirageLogService.shared.append(
                "Failed to start Mirage sync service: \(error.localizedDescription)",
                source: "mirage-sync"
            )
        }
    }

    private func stopOnMain() {
        isRunning = false
        listenPort = 0
        pairingTimer?.invalidate()
        pairingTimer = nil
        pairingGate.closePairingWindows()
        activePIN = nil
        activeQRToken = nil
        activeQRURI = nil

        pathMonitor?.cancel()
        pathMonitor = nil

        pendingProbeWorkItem?.cancel()
        pendingProbeWorkItem = nil
        invalidateProbes()
        probingDeviceIDs.removeAll()
        lastInboundProbeAt.removeAll()
        verifiedOnlinePeers.removeAll()
        isProbingSavedPeers = false

        stopBonjourOnMain()

        cancelAllOutgoingTransfers()
        server?.stop()
        server = nil

        let pendingProgressIDs = stateLock.withLock { () -> [UUID] in
            let ids = Array(activeIncomingProgressIDs.values)
            activeIncomingProgressIDs.removeAll()
            return ids
        }
        let cancelMessage = MirageSyncError.cancelled.localizedDescription
        for jobID in pendingProgressIDs {
            MobileTransferProgressModel.shared.fail(id: jobID, message: cancelMessage)
        }
    }

    private func refreshTrustedPeersOnMain() {
        let updated = trustStore.list()
        trustedPeers = updated
        let trustedByID = Dictionary(
            updated.map { ($0.deviceID, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        let bonjourIDs = Set(discoveredPeers.map(\.deviceID).filter { !$0.isEmpty })
        pruneVerifiedOnlinePeersOnMain(trustedByID: trustedByID, bonjourIDs: bonjourIDs)
    }

    private func pruneVerifiedOnlinePeersOnMain(
        trustedByID: [String: MirageSyncTrustedPeer],
        bonjourIDs: Set<String>
    ) {
        for (key, verified) in Array(verifiedOnlinePeers) {
            let isValid = !bonjourIDs.contains(key)
                && trustedByID[key].map {
                    !$0.lastHost.isEmpty
                        && $0.lastPort > 0
                        && verified.host == $0.lastHost
                        && verified.port == $0.lastPort
                } ?? false
            if !isValid {
                verifiedOnlinePeers.removeValue(forKey: key)
            }
        }
    }

    private func currentProbeEpoch() -> UInt64 {
        stateLock.withLock { probeEpoch }
    }

    @discardableResult
    private func invalidateProbes() -> (epoch: UInt64, wasInFlight: Bool) {
        stateLock.withLock {
            let hadInFlight = probeInFlight
            probeEpoch &+= 1
            probeInFlight = false
            return (probeEpoch, hadInFlight)
        }
    }

    private func scheduleSavedPeerReachabilityProbeOnMain(delay: TimeInterval = 1.2, force: Bool = false) {
        pendingProbeWorkItem?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.pendingProbeWorkItem = nil
            self.refreshSavedPeerReachabilityOnMain(force: force)
        }
        pendingProbeWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    private func refreshSavedPeerReachabilityOnMain(force: Bool) {
        guard isRunning else { return }
        if !force && stateLock.withLock({ probeInFlight }) {
            return
        }
        pendingProbeWorkItem?.cancel()
        pendingProbeWorkItem = nil
        guard let identity = stateLock.withLock({ localIdentity }) ?? (try? loadOrCreateIdentity()) else {
            return
        }

        let bonjourIDs = Set(discoveredPeers.map(\.deviceID).filter { !$0.isEmpty })
        let trustedList = trustStore.list()
        trustedPeers = trustedList
        let trustedByID = Dictionary(
            trustedList.map { ($0.deviceID, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        pruneVerifiedOnlinePeersOnMain(trustedByID: trustedByID, bonjourIDs: bonjourIDs)

        let candidates = trustedList.filter { peer in
            !bonjourIDs.contains(peer.deviceID) && !peer.lastHost.isEmpty && peer.lastPort > 0
        }
        guard !candidates.isEmpty else {
            invalidateProbes()
            probingDeviceIDs.removeAll()
            isProbingSavedPeers = false
            return
        }

        let myEpoch: UInt64? = stateLock.withLock {
            if !force && probeInFlight {
                return nil
            }
            probeEpoch &+= 1
            probeInFlight = true
            return probeEpoch
        }
        guard let myEpoch else { return }
        probingDeviceIDs.removeAll()
        isProbingSavedPeers = true

        let group = DispatchGroup()
        let concurrencyLimit = DispatchSemaphore(value: 4)
        for peer in candidates {
            group.enter()
            probeQueue.async { [weak self] in
                defer { group.leave() }
                guard let self else { return }
                concurrencyLimit.wait()
                defer { concurrencyLimit.signal() }
                guard self.currentProbeEpoch() == myEpoch else { return }
                let result = MirageSyncClient.probeTrustedPeer(
                    peer,
                    local: identity,
                    trustStore: self.trustStore,
                    connectTimeoutSeconds: 1.5,
                    handshakeTimeoutSeconds: 2.0,
                    isCancelled: { self.currentProbeEpoch() != myEpoch }
                )
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.isRunning, self.currentProbeEpoch() == myEpoch else { return }
                    self.applyProbeResultOnMain(result, for: peer)
                }
            }
        }
        group.notify(queue: .main) { [weak self] in
            guard let self, self.currentProbeEpoch() == myEpoch else { return }
            self.stateLock.withLock { self.probeInFlight = false }
            self.isProbingSavedPeers = false
        }
    }

    private func probeSavedPeerIfNeededOnMain(deviceID: String) {
        guard isRunning, !deviceID.isEmpty else { return }
        let bonjourIDs = Set(discoveredPeers.map(\.deviceID).filter { !$0.isEmpty })
        guard !bonjourIDs.contains(deviceID) else {
            verifiedOnlinePeers.removeValue(forKey: deviceID)
            return
        }
        guard let peer = trustStore.find(deviceID: deviceID),
              !peer.lastHost.isEmpty,
              peer.lastPort > 0 else {
            return
        }
        if let existing = verifiedOnlinePeers[deviceID],
           existing.host == peer.lastHost,
           existing.port == peer.lastPort {
            return
        }
        let now = ProcessInfo.processInfo.systemUptime
        if let last = lastInboundProbeAt[deviceID], now - last < 30 {
            return
        }
        guard probingDeviceIDs[deviceID] == nil,
              let identity = stateLock.withLock({ localIdentity }) else {
            return
        }
        lastInboundProbeAt[deviceID] = now
        let myEpoch = currentProbeEpoch()
        probingDeviceIDs[deviceID] = myEpoch
        probeQueue.async { [weak self] in
            guard let self else { return }
            let result = MirageSyncClient.probeTrustedPeer(
                peer,
                local: identity,
                trustStore: self.trustStore,
                connectTimeoutSeconds: 1.5,
                handshakeTimeoutSeconds: 2.0,
                isCancelled: { self.currentProbeEpoch() != myEpoch }
            )
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                if self.probingDeviceIDs[deviceID] == myEpoch {
                    self.probingDeviceIDs.removeValue(forKey: deviceID)
                }
                guard self.isRunning, self.currentProbeEpoch() == myEpoch else { return }
                self.applyProbeResultOnMain(result, for: peer)
            }
        }
    }

    private func applyProbeResultOnMain(
        _ result: MirageSyncPeerProbeResult,
        for peer: MirageSyncTrustedPeer
    ) {
        let bonjourIDs = Set(discoveredPeers.map(\.deviceID).filter { !$0.isEmpty })
        guard !bonjourIDs.contains(peer.deviceID) else {
            verifiedOnlinePeers.removeValue(forKey: peer.deviceID)
            return
        }
        switch result {
        case .reachable(let verified):
            refreshTrustedPeersOnMain()
            if let latest = trustStore.find(deviceID: peer.deviceID),
               latest.lastHost == verified.host,
               latest.lastPort == verified.port {
                verifiedOnlinePeers[peer.deviceID] = MirageSyncDiscoveredPeer(
                    serviceName: "saved-\(latest.deviceID)",
                    deviceID: latest.deviceID,
                    name: latest.deviceName,
                    platform: latest.platform,
                    capabilities: latest.capabilities.isEmpty ? verified.capabilities : latest.capabilities,
                    host: latest.lastHost,
                    port: latest.lastPort
                )
            } else {
                verifiedOnlinePeers.removeValue(forKey: peer.deviceID)
            }
        case .unreachable, .authRejected:
            if let current = verifiedOnlinePeers[peer.deviceID],
               current.host == peer.lastHost,
               current.port == peer.lastPort {
                verifiedOnlinePeers.removeValue(forKey: peer.deviceID)
            }
        }
    }

    private func updateActiveQRURIOnMain(
        addresses: [String],
        qrToken: String,
        identity: MirageSyncLocalIdentity
    ) {
        if let host = addresses.first, listenPort > 0 {
            let qrPayload = MirageSyncQRPairingPayload(
                version: MirageSyncProtocol.version,
                host: host,
                port: listenPort,
                fingerprintHex: identity.fingerprintHex,
                token: qrToken,
                deviceID: "",
                deviceName: ""
            )
            activeQRURI = qrPayload.uriString
        } else {
            activeQRURI = nil
        }
    }

    private func restartBonjourOnMain(identity: MirageSyncLocalIdentity, port: UInt16) {
        stopBonjourOnMain()
        let service = NetService(
            domain: "local.",
            type: MirageSyncProtocol.serviceType,
            name: "\(identity.deviceName)-\(String(identity.deviceID.prefix(6)))",
            port: Int32(port)
        )
        let txt: [String: Data] = [
            "v": Data("\(MirageSyncProtocol.version)".utf8),
            "id": Data(identity.deviceID.utf8),
            "name": Data(identity.deviceName.utf8),
            "platform": Data(identity.platform.utf8),
            "caps": Data(identity.capabilityWireStrings.joined(separator: ",").utf8),
        ]
        service.setTXTRecord(NetService.data(fromTXTRecord: txt))
        service.delegate = self
        service.publish()
        publisher = service

        let netBrowser = NetServiceBrowser()
        netBrowser.delegate = self
        netBrowser.searchForServices(ofType: MirageSyncProtocol.serviceType, inDomain: "local.")
        browser = netBrowser
    }

    private func stopBonjourOnMain() {
        browser?.stop()
        browser?.delegate = nil
        browser = nil

        publisher?.stop()
        publisher?.delegate = nil
        publisher = nil

        for service in pendingResolveServices.values {
            service.stop()
            service.delegate = nil
        }
        pendingResolveServices.removeAll()
        resolvedByServiceName.removeAll()
        discoveredPeers = []
    }

    private func startNetworkMonitorOnMain() {
        pathMonitor?.cancel()
        let monitor = NWPathMonitor()
        monitor.pathUpdateHandler = { [weak self] _ in
            DispatchQueue.main.async {
                self?.handleNetworkPathUpdateOnMain()
            }
        }
        monitor.start(queue: networkMonitorQueue)
        pathMonitor = monitor
    }

    private func handleNetworkPathUpdateOnMain() {
        guard isRunning, listenPort > 0 else { return }
        let updated = Self.activeIPv4Addresses()
        guard updated != localAddresses else { return }
        localAddresses = updated
        guard let identity = stateLock.withLock({ localIdentity }) else { return }
        if let qrToken = activeQRToken {
            updateActiveQRURIOnMain(addresses: updated, qrToken: qrToken, identity: identity)
        }
        invalidateProbes()
        probingDeviceIDs.removeAll()
        verifiedOnlinePeers.removeAll()
        lastInboundProbeAt.removeAll()
        isProbingSavedPeers = false
        restartBonjourOnMain(identity: identity, port: listenPort)
        scheduleSavedPeerReachabilityProbeOnMain(delay: 1.2, force: true)
    }

    private func loadOrCreateIdentity() throws -> MirageSyncLocalIdentity {
        if let cached = stateLock.withLock({ localIdentity }) {
            return cached
        }
        try FileManager.default.createDirectory(
            at: supportDir,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )

        let hadExistingMeta: Bool
        var meta: StoredIdentityMeta
        if let data = try? Data(contentsOf: metadataURL),
           let decoded = try? JSONDecoder().decode(StoredIdentityMeta.self, from: data),
           MirageSyncProtocol.isValidDeviceID(decoded.deviceID) {
            meta = decoded
            hadExistingMeta = true
        } else {
            meta = StoredIdentityMeta(deviceID: UUID().uuidString.uppercased())
            hadExistingMeta = false
            let data = try JSONEncoder().encode(meta)
            try data.write(to: metadataURL, options: .atomic)
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: metadataURL.path)
        }

        let signingKey: P256.Signing.PrivateKey
        if let keyData = try? Data(contentsOf: keyURL),
           let loaded = try? P256.Signing.PrivateKey(rawRepresentation: keyData) {
            signingKey = loaded
        } else {
            if hadExistingMeta {
                meta = StoredIdentityMeta(deviceID: UUID().uuidString.uppercased())
                if let rotatedData = try? JSONEncoder().encode(meta) {
                    try? rotatedData.write(to: metadataURL, options: .atomic)
                    try? FileManager.default.setAttributes(
                        [.posixPermissions: 0o600],
                        ofItemAtPath: metadataURL.path
                    )
                }
            }
            let created = MirageSyncCrypto.generateIdentityKey()
            try created.rawRepresentation.write(to: keyURL, options: .atomic)
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: keyURL.path)
            signingKey = created
        }

        let rawHostName = Host.current().localizedName ?? "Mac"
        let cleanName = MirageSyncProtocol.sanitizeDisplay(rawHostName, maxCodePoints: 64)
        let appVersion = (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String) ?? "1.0"
        let identity = MirageSyncLocalIdentity(
            deviceID: meta.deviceID,
            deviceName: cleanName.isEmpty ? "Mac" : cleanName,
            platform: "macos",
            appVersion: appVersion,
            capabilities: MirageSyncProtocol.Capability.allCases,
            signingKey: signingKey
        )
        stateLock.withLock {
            localIdentity = identity
        }
        return identity
    }

    private static func materializePresetWallpaper(_ wallpaper: WEWallpaper, to destination: URL) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: destination, withIntermediateDirectories: true)
        let layers = [wallpaper.renderDirectory] + wallpaper.assetOverlayDirectories.reversed()
        for layer in layers {
            guard MirageSyncManifestBuilder.isPlainDirectory(layer.path) else { continue }
            let layerResolved = layer.standardizedFileURL.resolvingSymlinksInPath()
            let layerPrefix = layerResolved.path.hasSuffix("/") ? layerResolved.path : layerResolved.path + "/"
            guard let enumerator = fm.enumerator(
                at: layerResolved,
                includingPropertiesForKeys: [.isSymbolicLinkKey, .isRegularFileKey, .isDirectoryKey],
                options: []
            ) else { continue }
            for case let url as URL in enumerator {
                if MirageSyncManifestBuilder.isSymbolicLink(url.path) { continue }
                let values = try url.resourceValues(
                    forKeys: [.isSymbolicLinkKey, .isRegularFileKey, .isDirectoryKey]
                )
                if values.isSymbolicLink == true
                    || values.isDirectory == true
                    || values.isRegularFile != true {
                    continue
                }
                let itemPath = url.standardizedFileURL.path
                guard itemPath.hasPrefix(layerPrefix) else { continue }
                let relative = String(itemPath.dropFirst(layerPrefix.count))
                guard MirageSyncProtocol.isSafeRelativePath(relative) else { continue }
                if relative.lowercased() == "project.json" { continue }
                let target = destination.appending(path: relative, directoryHint: .notDirectory)
                try fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
                if fm.fileExists(atPath: target.path) {
                    try fm.removeItem(at: target)
                }
                try fm.copyItem(at: url, to: target)
            }
        }
        var mergedProject = wallpaper.project
        mergedProject.dependency = nil
        mergedProject.preset = nil
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let projectData = try encoder.encode(mergedProject)
        let projectURL = destination.appending(path: "project.json", directoryHint: .notDirectory)
        try projectData.write(to: projectURL, options: .atomic)
    }

    // MARK: - Networking

    static func activeIPv4Addresses() -> [String] {
        var interfaces: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&interfaces) == 0, let first = interfaces else { return [] }
        defer { freeifaddrs(interfaces) }

        var preferred: [String] = []
        var fallback: [String] = []
        var cursor: UnsafeMutablePointer<ifaddrs>? = first
        while let iface = cursor?.pointee {
            defer { cursor = iface.ifa_next }
            let flags = Int32(iface.ifa_flags)
            guard (flags & IFF_UP) != 0,
                  (flags & IFF_LOOPBACK) == 0,
                  (flags & IFF_POINTOPOINT) == 0,
                  let addr = iface.ifa_addr,
                  addr.pointee.sa_family == UInt8(AF_INET) else { continue }
            let ifName = iface.ifa_name.map { String(cString: $0) } ?? ""
            guard !ifName.hasPrefix("utun"),
                  !ifName.hasPrefix("ipsec"),
                  !ifName.hasPrefix("ppp") else { continue }
            var copy = addr.pointee
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            let resolved = getnameinfo(
                &copy,
                socklen_t(copy.sa_len),
                &host,
                socklen_t(host.count),
                nil,
                0,
                NI_NUMERICHOST
            )
            if resolved == 0 {
                let ip = String(cString: host)
                if ip.hasPrefix("169.254.") || ip.hasPrefix("198.18.") { continue }
                if ifName.hasPrefix("en") || isRFC1918LAN(ip) {
                    if !preferred.contains(ip) { preferred.append(ip) }
                } else if !fallback.contains(ip) {
                    fallback.append(ip)
                }
            }
        }
        return preferred + fallback
    }

    private static func isRFC1918LAN(_ ip: String) -> Bool {
        if ip.hasPrefix("192.168.") || ip.hasPrefix("10.") { return true }
        if ip.hasPrefix("172.") {
            let parts = ip.split(separator: ".")
            if parts.count >= 2, let second = Int(parts[1]), (16...31).contains(second) {
                return true
            }
        }
        return false
    }
}

// MARK: - MirageSyncReceiveDelegate

extension MirageSyncService: MirageSyncReceiveDelegate {
    func syncTransferEngine(
        didReceiveOffer offer: MirageSyncTransferOffer,
        from sender: MirageSyncPeerInfo
    ) -> MirageSyncTransferAccept {
        guard isPeerStillTrusted(sender) else {
            return MirageSyncTransferAccept(
                transferID: offer.transferID,
                accepted: false,
                reason: MirageSyncProtocol.ErrorCode.authFailed.rawValue,
                conflictPolicy: .replace,
                resume: []
            )
        }
        guard MirageSyncProtocol.isSupportedWallpaperType(offer.type) else {
            return MirageSyncTransferAccept(
                transferID: offer.transferID,
                accepted: false,
                reason: MirageSyncProtocol.ErrorCode.unsupportedType.rawValue,
                conflictPolicy: .replace,
                resume: []
            )
        }
        let existingDir = syncTransferEngine(existingDirectoryFor: offer)
        let offerStageDir = MirageSyncTransferEngine.stagingDirectory(
            in: stagingDir,
            forTransferID: offer.transferID
        )
        let plans = MirageSyncTransferEngine.planResume(
            offer: offer,
            stagingDir: offerStageDir,
            existingDir: existingDir
        )
        let jobID = MobileTransferProgressModel.shared.startIncoming(
            wallpaperTitle: offer.title,
            peerName: sender.deviceName
        )
        let canonicalID = MirageSyncProtocol.canonicalTransferID(offer.transferID)
        stateLock.withLock {
            activeIncomingProgressIDs[canonicalID] = jobID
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
        if let existing = WallpaperLibrary.shared.workshopItemDirectory(for: offer.wallpaperID) {
            return existing
        }
        return WallpaperLibrary.shared.managedWorkshopDirectory
            .appending(path: offer.wallpaperID, directoryHint: .isDirectory)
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
            isAuthorized: { self.isPeerStillTrusted(sender) },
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
        let canonicalID = MirageSyncProtocol.canonicalTransferID(offer.transferID)
        let jobID = stateLock.withLock {
            activeIncomingProgressIDs.removeValue(forKey: canonicalID)
        }
        do {
            guard isAuthorized() else {
                throw MirageSyncError.authRejected(
                    status: MirageSyncProtocol.AuthStatus.failed.rawValue,
                    message: L("该设备已从信任列表中移除。")
                )
            }
            if isCancelled() || Task.isCancelled {
                throw MirageSyncError.cancelled
            }
            let request = MirageSyncIngestRequest(
                workshopID: offer.wallpaperID,
                sourceKind: MirageSyncProtocol.SourceKind(wireValue: offer.sourceKind),
                titleFallback: offer.title,
                conflictPolicy: .replace
            )
            let result = try MirageSyncLibraryIngestor.ingestDirectory(
                managedWorkshopDir: WallpaperLibrary.shared.managedWorkshopDirectory,
                importedDir: WallpaperLibrary.shared.importedDirectory,
                stagedDir: stagedDir,
                request: request,
                isAuthorized: isAuthorized,
                isCancelled: isCancelled,
                verifyLoadable: { stagedURL in
                    let loaded = WEWallpaper.load(from: stagedURL)
                    guard loaded.isValid,
                          loaded.kind != .unsupported,
                          MirageSyncManifestBuilder.isRegularFileWithoutSymlink(loaded.resolvedEntryURL.path) else {
                        throw MirageSyncError.invalidManifest(L("接收的壁纸清单无法被壁纸库加载。"))
                    }
                }
            )
            if !result.skipped {
                WallpaperLibrary.shared.recordAdded(
                    at: result.destinationDirectory,
                    workshopID: result.isWorkshop ? result.savedID : nil
                )
                DispatchQueue.main.async {
                    WallpaperLibrary.shared.libraryDidChange(at: result.destinationDirectory)
                }
            }
            if let jobID {
                MobileTransferProgressModel.shared.complete(id: jobID)
            }
            return result.savedID
        } catch {
            if let jobID {
                MobileTransferProgressModel.shared.fail(id: jobID, message: error.localizedDescription)
            }
            throw error
        }
    }

    func syncTransferEngine(didAbortTransferID transferID: String, error: Error) {
        let canonicalID = MirageSyncProtocol.canonicalTransferID(transferID)
        let jobID = stateLock.withLock {
            activeIncomingProgressIDs.removeValue(forKey: canonicalID)
        }
        if let jobID {
            MobileTransferProgressModel.shared.fail(id: jobID, message: error.localizedDescription)
        }
    }
}

// MARK: - NetServiceBrowserDelegate & NetServiceDelegate

extension MirageSyncService: NetServiceBrowserDelegate, NetServiceDelegate {
    func netServiceBrowser(_ browser: NetServiceBrowser, didFind service: NetService, moreComing: Bool) {
        pendingResolveServices[service.name] = service
        service.delegate = self
        service.resolve(withTimeout: 8.0)
    }

    func netServiceBrowser(_ browser: NetServiceBrowser, didRemove service: NetService, moreComing: Bool) {
        pendingResolveServices.removeValue(forKey: service.name)?.stop()
        let removed = resolvedByServiceName.removeValue(forKey: service.name)
        if let removedID = removed?.deviceID,
           !removedID.isEmpty,
           !resolvedByServiceName.values.contains(where: { $0.deviceID == removedID }) {
            verifiedOnlinePeers.removeValue(forKey: removedID)
        }
        if !moreComing {
            publishDiscoveredPeers()
        }
    }

    func netServiceDidResolveAddress(_ sender: NetService) {
        updateDiscoveredService(sender)
    }

    func netService(_ sender: NetService, didUpdateTXTRecord data: Data) {
        updateDiscoveredService(sender, overrideTXT: data)
    }

    func netService(_ sender: NetService, didNotResolve errorDict: [String: NSNumber]) {
        pendingResolveServices.removeValue(forKey: sender.name)
    }

    private func updateDiscoveredService(_ sender: NetService, overrideTXT: Data? = nil) {
        guard let txtData = overrideTXT ?? sender.txtRecordData() else { return }
        let rawTXT = NetService.dictionary(fromTXTRecord: txtData)
        var txt: [String: String] = [:]
        for (key, value) in rawTXT {
            if let str = String(data: value, encoding: .utf8) {
                txt[key] = str
            }
        }
        if let advertisedVersion = txt["v"], !advertisedVersion.isEmpty,
           advertisedVersion != "\(MirageSyncProtocol.version)" {
            resolvedByServiceName.removeValue(forKey: sender.name)
            publishDiscoveredPeers()
            return
        }
        let remoteDeviceID = txt["id"] ?? ""
        if let localID = stateLock.withLock({ localIdentity?.deviceID }),
           !remoteDeviceID.isEmpty,
           remoteDeviceID == localID {
            pendingResolveServices.removeValue(forKey: sender.name)
            return
        }
        guard let host = Self.extractHost(from: sender), sender.port > 0,
              let port = UInt16(exactly: sender.port) else {
            return
        }
        let name = MirageSyncProtocol.sanitizeDisplay(txt["name"] ?? sender.name, maxCodePoints: 64)
        let platform = MirageSyncProtocol.sanitizeDisplay(txt["platform"] ?? "", maxCodePoints: 32).lowercased()
        let caps = (txt["caps"] ?? "")
            .split(separator: ",")
            .map { String($0).trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        let peer = MirageSyncDiscoveredPeer(
            serviceName: sender.name,
            deviceID: remoteDeviceID,
            name: name.isEmpty ? sender.name : name,
            platform: platform,
            capabilities: caps,
            host: host,
            port: port
        )
        resolvedByServiceName[sender.name] = peer
        if !remoteDeviceID.isEmpty {
            verifiedOnlinePeers.removeValue(forKey: remoteDeviceID)
        }
        if !remoteDeviceID.isEmpty,
           let (existing, generation) = trustStore.findWithGeneration(deviceID: remoteDeviceID) {
            let updatedCaps = caps.isEmpty ? existing.capabilities : caps
            let updated = MirageSyncTrustedPeer(
                deviceID: existing.deviceID,
                deviceName: peer.name,
                platform: platform.isEmpty ? existing.platform : platform,
                fingerprintHex: existing.fingerprintHex,
                pairedAtMs: existing.pairedAtMs,
                lastHost: host,
                lastPort: port,
                capabilities: updatedCaps
            )
            if updated != existing,
               (try? trustStore.updateIfTrusted(
                   updated,
                   expectedFingerprintHex: existing.fingerprintHex,
                   expectedGeneration: generation
               )) == true {
                refreshTrustedPeersOnMain()
            }
        }
        publishDiscoveredPeers()
    }

    private func publishDiscoveredPeers() {
        discoveredPeers = resolvedByServiceName.values.sorted {
            $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
        }
    }

    private static func extractHost(from service: NetService) -> String? {
        if let addresses = service.addresses {
            for data in addresses {
                var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                let family = data.withUnsafeBytes { raw -> Int32 in
                    guard let sa = raw.baseAddress?.assumingMemoryBound(to: sockaddr.self) else {
                        return AF_UNSPEC
                    }
                    let fam = Int32(sa.pointee.sa_family)
                    guard fam == AF_INET else { return AF_UNSPEC }
                    let hostRc = getnameinfo(
                        sa,
                        socklen_t(data.count),
                        &host,
                        socklen_t(host.count),
                        nil,
                        0,
                        NI_NUMERICHOST
                    )
                    return hostRc == 0 ? fam : AF_UNSPEC
                }
                if family == AF_INET {
                    let ip = String(cString: host)
                    if !ip.hasPrefix("127.") && !ip.hasPrefix("169.254.") && !ip.hasPrefix("198.18.") {
                        return ip
                    }
                }
            }
        }
        if let hostName = service.hostName, !hostName.isEmpty {
            return hostName.hasSuffix(".") ? String(hostName.dropLast()) : hostName
        }
        return nil
    }
}
