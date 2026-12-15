//
//  MobileTransferQueue.swift
//  Mirage Wallpaper
//
//  Created by dawalishi821 on 2026/12/13.
//  Copyright © 2026 王孝慈. All rights reserved.
//

import Foundation

@MainActor
final class MobileTransferQueue {
    static let shared = MobileTransferQueue()

    enum EnqueueStatus: Equatable {
        case started
        case queued(position: Int)
        case duplicate
    }

    final class CancellationFlag: @unchecked Sendable {
        private let lock = NSLock()
        private var cancelled = false
        private let rawFlag: UnsafeMutablePointer<Int32>
        let bakeCancellation = WallpaperBakeCancellation()

        init() {
            rawFlag = UnsafeMutablePointer<Int32>.allocate(capacity: 1)
            rawFlag.initialize(to: 0)
        }

        deinit {
            rawFlag.deinitialize(count: 1)
            rawFlag.deallocate()
        }

        var rawFlagPointer: UnsafePointer<Int32> {
            UnsafePointer(rawFlag)
        }

        var isCancelled: Bool {
            lock.withLock { cancelled }
        }

        func cancel() {
            let shouldCancel = lock.withLock { () -> Bool in
                if cancelled { return false }
                cancelled = true
                rawFlag.pointee = 1
                return true
            }
            if shouldCancel {
                bakeCancellation.cancel()
            }
        }
    }

    private enum Payload {
        case peerSync(
            wallpaper: WEWallpaper,
            peer: MirageSyncDiscoveredPeer,
            service: MirageSyncService,
            completion: (@MainActor @Sendable (Result<Void, Error>) -> Void)?
        )
        case officialDevice(
            wallpaper: WEWallpaper,
            device: MobileDevice,
            sceneOptions: SceneMobileExportOptions,
            viewModel: MobileDevicesViewModel,
            completion: (@MainActor (Result<Void, Error>) -> Void)?
        )
        case fileExport(
            wallpaper: WEWallpaper,
            outputURL: URL,
            sceneOptions: SceneMobileExportOptions,
            contentViewModel: ContentViewModel?,
            completion: (@MainActor (Result<Void, Error>) -> Void)?
        )
    }

    private struct Entry {
        let id = UUID()
        let dedupeKey: String
        let peerDeviceID: String?
        let officialDeviceID: String?
        let fileExportPath: String?
        let payload: Payload
    }

    private var activeEntry: Entry?
    private var queuedEntries: [Entry] = []

    private init() {}

    var reservedFileExportPaths: Set<String> {
        var paths = Set<String>()
        if let path = activeEntry?.fileExportPath {
            paths.insert(path)
        }
        for entry in queuedEntries {
            if let path = entry.fileExportPath {
                paths.insert(path)
            }
        }
        return paths
    }

    @discardableResult
    func enqueuePeerSync(
        wallpaper: WEWallpaper,
        to peer: MirageSyncDiscoveredPeer,
        service: MirageSyncService,
        completion: (@MainActor @Sendable (Result<Void, Error>) -> Void)? = nil
    ) -> EnqueueStatus {
        let targetKey = peer.deviceID.isEmpty ? "\(peer.host):\(peer.port)" : peer.deviceID
        let entry = Entry(
            dedupeKey: "peer:\(wallpaper.id)@\(targetKey)",
            peerDeviceID: peer.deviceID.isEmpty ? nil : peer.deviceID,
            officialDeviceID: nil,
            fileExportPath: nil,
            payload: .peerSync(
                wallpaper: wallpaper,
                peer: peer,
                service: service,
                completion: completion
            )
        )
        return enqueue(entry)
    }

    @discardableResult
    func enqueueOfficialDevice(
        wallpaper: WEWallpaper,
        to device: MobileDevice,
        sceneOptions: SceneMobileExportOptions = .init(),
        viewModel: MobileDevicesViewModel,
        completion: (@MainActor (Result<Void, Error>) -> Void)? = nil
    ) -> EnqueueStatus {
        let entry = Entry(
            dedupeKey: "official:\(wallpaper.id)@\(device.id)",
            peerDeviceID: nil,
            officialDeviceID: device.id,
            fileExportPath: nil,
            payload: .officialDevice(
                wallpaper: wallpaper,
                device: device,
                sceneOptions: sceneOptions,
                viewModel: viewModel,
                completion: completion
            )
        )
        return enqueue(entry)
    }

    @discardableResult
    func enqueueFileExport(
        wallpaper: WEWallpaper,
        to outputURL: URL,
        sceneOptions: SceneMobileExportOptions = .init(),
        contentViewModel: ContentViewModel? = nil,
        completion: (@MainActor (Result<Void, Error>) -> Void)? = nil
    ) -> EnqueueStatus {
        let standardizedPath = outputURL.standardizedFileURL.path
        let entry = Entry(
            dedupeKey: "file:\(wallpaper.id)@\(standardizedPath)",
            peerDeviceID: nil,
            officialDeviceID: nil,
            fileExportPath: standardizedPath.lowercased(),
            payload: .fileExport(
                wallpaper: wallpaper,
                outputURL: outputURL,
                sceneOptions: sceneOptions,
                contentViewModel: contentViewModel,
                completion: completion
            )
        )
        return enqueue(entry)
    }

    func prunePeer(deviceID: String) {
        guard !deviceID.isEmpty else { return }
        pruneQueued(where: { $0.peerDeviceID == deviceID }, error: MirageSyncError.cancelled)
    }

    func pruneOfficialDevice(deviceID: String) {
        guard !deviceID.isEmpty else { return }
        pruneQueued(where: { $0.officialDeviceID == deviceID }, error: MobilePairingError.deviceNotConnected)
    }

    func pruneAllOfficialDevices() {
        pruneQueued(where: { $0.officialDeviceID != nil }, error: MobilePairingError.deviceNotConnected)
    }

    func clearQueuedOutbound() {
        pruneQueued(where: { _ in true }, error: CancellationError())
    }

    func cancelAllOutbound(activeJobID: UUID? = nil) {
        clearQueuedOutbound()
        if let activeJobID {
            MobileTransferProgressModel.shared.cancel(id: activeJobID)
        }
    }

    private func pruneQueued(where predicate: (Entry) -> Bool, error: Error) {
        var removed: [Entry] = []
        queuedEntries.removeAll { entry in
            guard predicate(entry) else { return false }
            removed.append(entry)
            return true
        }
        syncQueuedCount()
        for entry in removed {
            completeCancelled(entry, error: error)
        }
    }

    private func enqueue(_ entry: Entry) -> EnqueueStatus {
        if hasActiveOrQueued(dedupeKey: entry.dedupeKey) {
            return .duplicate
        }
        if activeEntry == nil {
            activeEntry = entry
            syncQueuedCount()
            start(entry)
            return .started
        }
        queuedEntries.append(entry)
        syncQueuedCount()
        return .queued(position: queuedEntries.count)
    }

    private func hasActiveOrQueued(dedupeKey: String) -> Bool {
        activeEntry?.dedupeKey == dedupeKey
            || queuedEntries.contains { $0.dedupeKey == dedupeKey }
    }

    private func start(_ entry: Entry) {
        let entryID = entry.id
        switch entry.payload {
        case .peerSync(let wallpaper, let peer, let service, let completion):
            service.performQueuedSend(wallpaper: wallpaper, to: peer) { [weak self] result in
                completion?(result)
                self?.finishActive(id: entryID)
            }
        case .officialDevice(let wallpaper, let device, let sceneOptions, let viewModel, let completion):
            viewModel.performQueuedSend(
                wallpaper: wallpaper,
                to: device,
                sceneOptions: sceneOptions
            ) { [weak self] result in
                completion?(result)
                self?.finishActive(id: entryID)
            }
        case .fileExport(let wallpaper, let outputURL, let sceneOptions, let contentViewModel, let completion):
            performQueuedFileExport(
                wallpaper: wallpaper,
                to: outputURL,
                sceneOptions: sceneOptions,
                contentViewModel: contentViewModel
            ) { [weak self] result in
                completion?(result)
                self?.finishActive(id: entryID)
            }
        }
    }

    private func finishActive(id: UUID) {
        guard activeEntry?.id == id else { return }
        activeEntry = nil
        guard !queuedEntries.isEmpty else {
            syncQueuedCount()
            return
        }
        let next = queuedEntries.removeFirst()
        activeEntry = next
        syncQueuedCount()
        start(next)
    }

    private func syncQueuedCount() {
        MobileTransferProgressModel.shared.setQueuedOutboundCount(queuedEntries.count)
    }

    private func completeCancelled(_ entry: Entry, error: Error) {
        switch entry.payload {
        case .peerSync(_, _, _, let completion):
            completion?(.failure(error))
        case .officialDevice(_, _, _, _, let completion):
            completion?(.failure(error))
        case .fileExport(_, _, _, _, let completion):
            completion?(.failure(error))
        }
    }

    private func performQueuedFileExport(
        wallpaper: WEWallpaper,
        to outputURL: URL,
        sceneOptions: SceneMobileExportOptions,
        contentViewModel: ContentViewModel?,
        completion: @escaping @MainActor (Result<Void, Error>) -> Void
    ) {
        let progressModel = MobileTransferProgressModel.shared
        let progressID = progressModel.startExport(
            wallpaperTitle: wallpaper.project.title,
            initialPhase: wallpaper.kind == .scene ? .converting : .preparing
        )
        let cancelFlag = CancellationFlag()
        progressModel.setCancelHandler(id: progressID) {
            cancelFlag.cancel()
        }

        Task { @MainActor in
            defer {
                progressModel.setCancelHandler(id: progressID, handler: nil)
            }
            do {
                if cancelFlag.isCancelled { throw CancellationError() }
                try await MobileWallpaperExportService.export(
                    wallpaper,
                    to: outputURL,
                    options: sceneOptions,
                    progressID: progressID,
                    cancellation: cancelFlag
                )
                if cancelFlag.isCancelled { throw CancellationError() }
                progressModel.complete(id: progressID)
                completion(.success(()))
            } catch {
                if cancelFlag.isCancelled || error is CancellationError {
                    try? FileManager.default.removeItem(at: outputURL)
                    progressModel.dismiss(id: progressID)
                    completion(.failure(CancellationError()))
                    return
                }
                progressModel.fail(id: progressID, message: error.localizedDescription)
                if self.queuedEntries.isEmpty {
                    contentViewModel?.screenSaverFeedback = ScreenSaverFeedback(
                        title: L("导出 .mpkg 失败"),
                        message: error.localizedDescription
                    )
                }
                completion(.failure(error))
            }
        }
    }
}
