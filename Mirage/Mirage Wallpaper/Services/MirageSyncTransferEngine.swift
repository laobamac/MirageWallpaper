//
//  Mirage Wallpaper
//
//  Copyright © 2026 王孝慈. All rights reserved.
//

import Foundation

// MARK: - Receive Delegate

protocol MirageSyncReceiveDelegate: AnyObject {
    func syncTransferEngine(
        didReceiveOffer offer: MirageSyncTransferOffer,
        from sender: MirageSyncPeerInfo
    ) -> MirageSyncTransferAccept

    func syncTransferEngine(existingDirectoryFor offer: MirageSyncTransferOffer) -> URL?

    func syncTransferEngine(
        commitStagedDirectory stagedDir: URL,
        for offer: MirageSyncTransferOffer,
        from sender: MirageSyncPeerInfo
    ) throws -> String

    func syncTransferEngine(
        commitStagedDirectory stagedDir: URL,
        for offer: MirageSyncTransferOffer,
        from sender: MirageSyncPeerInfo,
        isAuthorized: () -> Bool,
        isCancelled: () -> Bool
    ) throws -> String

    func syncTransferEngine(didAbortTransferID transferID: String, error: Error)
}

extension MirageSyncReceiveDelegate {
    func syncTransferEngine(existingDirectoryFor offer: MirageSyncTransferOffer) -> URL? { nil }

    func syncTransferEngine(
        commitStagedDirectory stagedDir: URL,
        for offer: MirageSyncTransferOffer,
        from sender: MirageSyncPeerInfo,
        isAuthorized: () -> Bool,
        isCancelled: () -> Bool
    ) throws -> String {
        guard isAuthorized() else {
            throw MirageSyncError.authRejected(
                status: MirageSyncProtocol.AuthStatus.failed.rawValue,
                message: L("该设备已从信任列表中移除。")
            )
        }
        if isCancelled() || Task.isCancelled {
            throw MirageSyncError.cancelled
        }
        return try syncTransferEngine(
            commitStagedDirectory: stagedDir,
            for: offer,
            from: sender
        )
    }

    func syncTransferEngine(didAbortTransferID transferID: String, error: Error) {}
}

// MARK: - Transfer Engine

enum MirageSyncTransferEngine {
    struct Timeouts: Sendable {
        let controlAccept: TimeInterval
        let controlResult: TimeInterval
        let streamIdle: TimeInterval

        static let `default` = Timeouts(
            controlAccept: 60,
            controlResult: 120,
            streamIdle: 30
        )
    }

    private struct StageSidecar: Codable {
        let senderDeviceID: String
        let manifestFingerprint: String
    }

    private static let minFreeSpaceBufferBytes: UInt64 = 32 * 1024 * 1024

    private struct ActiveTransferKey: Hashable {
        let stagingRootPath: String
        let transferID: String
    }

    private final class ActiveTransferRegistry: @unchecked Sendable {
        static let shared = ActiveTransferRegistry()
        private let lock = NSLock()
        private var active: Set<ActiveTransferKey> = []

        func acquire(stagingRoot: URL, transferID: String) -> ActiveTransferKey? {
            let canonicalRoot = stagingRoot.standardizedFileURL.resolvingSymlinksInPath().path
            let canonicalID = MirageSyncProtocol.canonicalTransferID(transferID)
            let key = ActiveTransferKey(stagingRootPath: canonicalRoot, transferID: canonicalID)
            return lock.withLock {
                active.insert(key).inserted ? key : nil
            }
        }

        func release(_ key: ActiveTransferKey) {
            _ = lock.withLock {
                active.remove(key)
            }
        }
    }

    static func stagingDirectory(in stagingRoot: URL, forTransferID transferID: String) -> URL {
        stagingRoot.appending(
            path: MirageSyncProtocol.canonicalTransferID(transferID),
            directoryHint: .isDirectory
        )
    }

    private static func stageSidecarURL(in stagingRoot: URL, forTransferID transferID: String) -> URL {
        stagingRoot.appending(
            path: "\(MirageSyncProtocol.canonicalTransferID(transferID)).meta.json",
            directoryHint: .notDirectory
        )
    }

    // MARK: - Resume Planning & Send

    static func planResume(
        offer: MirageSyncTransferOffer,
        stagingDir: URL?,
        existingDir: URL?
    ) -> [MirageSyncResumePlan] {
        var plans: [MirageSyncResumePlan] = []
        for entry in offer.files {
            if let existingDir,
               MirageSyncManifestBuilder.isPlainDirectory(existingDir.path),
               let existing = try? MirageSyncManifestBuilder.resolveContainedNoLinks(
                   root: existingDir,
                   relativePath: entry.path
               ),
               MirageSyncManifestBuilder.isRegularFileWithoutSymlink(existing.path),
               MirageSyncManifestBuilder.fileSize(at: existing) == entry.size,
               (try? MirageSyncManifestBuilder.sha256File(at: existing)) == entry.sha256 {
                plans.append(MirageSyncResumePlan(index: entry.index, offset: 0, skip: true))
                continue
            }
            if let stagingDir,
               MirageSyncManifestBuilder.isPlainDirectory(stagingDir.path),
               let staged = try? MirageSyncManifestBuilder.resolveContainedNoLinks(
                   root: stagingDir,
                   relativePath: entry.path
               ),
               MirageSyncManifestBuilder.isRegularFileWithoutSymlink(staged.path),
               let size = MirageSyncManifestBuilder.fileSize(at: staged),
               size > 0,
               size <= entry.size {
                if size == entry.size {
                    if (try? MirageSyncManifestBuilder.sha256File(at: staged)) == entry.sha256 {
                        plans.append(MirageSyncResumePlan(index: entry.index, offset: size, skip: false))
                    }
                } else {
                    plans.append(MirageSyncResumePlan(index: entry.index, offset: size, skip: false))
                }
            }
        }
        return plans
    }

    @discardableResult
    static func sendDirectory(
        session: MirageSyncSession,
        directory: URL,
        offer: MirageSyncTransferOffer,
        timeouts: Timeouts = .default,
        isCancelled: () -> Bool = { false },
        onProgress: ((UInt64, UInt64, String) -> Void)? = nil
    ) throws -> MirageSyncTransferResult {
        try MirageSyncProtocol.validateOffer(offer)
        let encodedOffer = try MirageSyncProtocol.encodeOffer(offer)
        let negotiatedFrameLimit = min(MirageSyncProtocol.maxOfferFrame, session.remotePeer.maxOfferFrame)
        let negotiatedPlaintextLimit = max(0, negotiatedFrameLimit - MirageSyncProtocol.gcmTagBytes)
        guard encodedOffer.count <= negotiatedPlaintextLimit else {
            throw MirageSyncError.invalidManifest(
                "Transfer offer exceeds peer negotiated frame limit (\(encodedOffer.count) > \(negotiatedPlaintextLimit) bytes)"
            )
        }
        guard MirageSyncManifestBuilder.isPlainDirectory(directory.path) else {
            throw MirageSyncError.io(L("源壁纸目录不可用"))
        }
        let transport = session.transport
        if isCancelled() || Task.isCancelled { throw MirageSyncError.cancelled }

        do {
            try transport.writeFrame(
                type: .transferOffer,
                plaintext: encodedOffer,
                idleTimeout: timeouts.streamIdle,
                isCancelled: isCancelled
            )

            let accept = try awaitControlFrame(
                expectedType: .transferAccept,
                transferID: offer.transferID,
                transport: transport,
                timeout: timeouts.controlAccept,
                isCancelled: isCancelled
            ) { dict in
                let parsed = try MirageSyncTransferAccept(dictionary: dict)
                return (parsed.transferID, parsed)
            }

            guard accept.accepted else {
                let code = accept.reason.isEmpty ? MirageSyncProtocol.ErrorCode.userDeclined.rawValue : accept.reason
                throw MirageSyncError.transferFailed(code: code, message: "")
            }

            let resumeMap = try indexResume(accept: accept, offer: offer)
            var completedBytes: UInt64 = 0
            for entry in offer.files {
                if let plan = resumeMap[entry.index] {
                    completedBytes += plan.skip ? entry.size : plan.offset
                }
            }
            onProgress?(completedBytes, offer.totalBytes, "")

            for entry in offer.files {
                if isCancelled() || Task.isCancelled { throw MirageSyncError.cancelled }
                let plan = resumeMap[entry.index]
                if plan?.skip == true { continue }
                let startOffset = plan?.offset ?? 0
                try streamOutgoingFile(
                    entry: entry,
                    startOffset: startOffset,
                    rootDirectory: directory,
                    transferID: offer.transferID,
                    totalBytes: offer.totalBytes,
                    completedBytes: &completedBytes,
                    transport: transport,
                    idleTimeout: timeouts.streamIdle,
                    isCancelled: isCancelled,
                    onProgress: onProgress
                )
            }
            if isCancelled() || Task.isCancelled { throw MirageSyncError.cancelled }
            try transport.writeJSON(
                type: .transferCommit,
                object: ["transferId": offer.transferID],
                idleTimeout: timeouts.streamIdle,
                isCancelled: isCancelled
            )

            let result = try awaitControlFrame(
                expectedType: .transferResult,
                transferID: offer.transferID,
                transport: transport,
                timeout: timeouts.controlResult,
                isCancelled: isCancelled
            ) { dict in
                let parsed = try MirageSyncTransferResult(dictionary: dict)
                return (parsed.transferID, parsed)
            }

            guard result.ok else {
                let code = result.errorCode.isEmpty ? MirageSyncProtocol.ErrorCode.io.rawValue : result.errorCode
                throw MirageSyncError.transferFailed(code: code, message: result.message)
            }
            return result
        } catch MirageSyncError.cancelled {
            sendCancelBestEffort(transport: transport, transferID: offer.transferID, reason: "Cancelled by sender")
            throw MirageSyncError.cancelled
        }
    }

    // MARK: - Receive

    @discardableResult
    static func receiveTransfer(
        session: MirageSyncSession,
        offer: MirageSyncTransferOffer,
        stagingRoot: URL,
        delegate: MirageSyncReceiveDelegate,
        isAuthorized: () -> Bool = { true },
        isCancelled: () -> Bool = { false },
        timeouts: Timeouts = .default,
        onProgress: ((UInt64, UInt64, String) -> Void)? = nil
    ) throws -> MirageSyncTransferResult {
        let transport = session.transport
        let transferID = offer.transferID

        do {
            try MirageSyncProtocol.validateOffer(offer)
        } catch {
            sendRejectBestEffort(transport: transport, transferID: transferID, reason: .invalidManifest)
            throw error
        }

        guard isAuthorized() else {
            sendRejectBestEffort(transport: transport, transferID: transferID, reason: .authFailed)
            throw MirageSyncError.authRejected(
                status: MirageSyncProtocol.AuthStatus.failed.rawValue,
                message: L("该设备已从信任列表中移除。")
            )
        }

        guard let activeLease = ActiveTransferRegistry.shared.acquire(
            stagingRoot: stagingRoot,
            transferID: transferID
        ) else {
            sendRejectBestEffort(transport: transport, transferID: transferID, reason: .busy)
            throw MirageSyncError.transferFailed(
                code: MirageSyncProtocol.ErrorCode.busy.rawValue,
                message: ""
            )
        }
        defer { ActiveTransferRegistry.shared.release(activeLease) }

        var didAcceptOffer = false
        var didInvokeCommit = false

        do {
            let prepared = try prepareReceiveContext(
                session: session,
                offer: offer,
                stagingRoot: stagingRoot,
                delegate: delegate,
                didAcceptOffer: &didAcceptOffer,
                isAuthorized: isAuthorized,
                isCancelled: isCancelled,
                idleTimeout: timeouts.streamIdle
            )

            try transport.writeJSON(
                type: .transferAccept,
                object: prepared.accept.dictionaryRepresentation,
                idleTimeout: timeouts.streamIdle,
                isCancelled: { isCancelled() || !isAuthorized() }
            )
            onProgress?(prepared.bytesPresent, offer.totalBytes, "")

            var state = IncomingStreamState(
                offer: offer,
                resumeMap: prepared.resumeMap,
                stagedDir: prepared.stagedDir,
                sidecarURL: prepared.sidecarURL,
                initialProgress: prepared.bytesPresent
            )
            defer { state.closeActiveHandle() }

            do {
                while true {
                    guard isAuthorized() else {
                        throw MirageSyncError.authRejected(
                            status: MirageSyncProtocol.AuthStatus.failed.rawValue,
                            message: L("该设备已从信任列表中移除。")
                        )
                    }
                    if isCancelled() || Task.isCancelled { throw MirageSyncError.cancelled }

                    let frame = try transport.readFrame(
                        idleTimeout: timeouts.streamIdle,
                        isCancelled: { isCancelled() || !isAuthorized() }
                    )
                    switch frame.type {
                    case .ping:
                        replyPong(transport: transport, ping: try? frame.jsonDictionary())

                    case .transferCancel:
                        state.closeActiveHandle()
                        cleanupStaging(stagedDir: prepared.stagedDir, sidecarURL: prepared.sidecarURL)
                        throw MirageSyncError.cancelled

                    case .fileHeader:
                        try state.beginFile(from: try frame.jsonDictionary())

                    case .fileChunk:
                        try state.appendChunk(frame.payload, onProgress: onProgress)

                    case .transferCommit:
                        return try finalizeCommit(
                            commitPayload: try frame.jsonDictionary(),
                            state: state,
                            session: session,
                            delegate: delegate,
                            didInvokeCommit: &didInvokeCommit,
                            isAuthorized: isAuthorized,
                            isCancelled: isCancelled,
                            idleTimeout: timeouts.streamIdle
                        )

                    default:
                        throw MirageSyncError.protocolError(
                            "Unexpected frame 0x\(String(frame.rawType, radix: 16))"
                        )
                    }
                }
            } catch let error as MirageSyncError {
                state.closeActiveHandle()
                if !isAuthorized() {
                    cleanupStaging(stagedDir: prepared.stagedDir, sidecarURL: prepared.sidecarURL)
                    let authError = MirageSyncError.authRejected(
                        status: MirageSyncProtocol.AuthStatus.failed.rawValue,
                        message: L("该设备已从信任列表中移除。")
                    )
                    sendResultErrorBestEffort(
                        transport: transport,
                        transferID: transferID,
                        errorCode: authError.errorCode,
                        message: authError.localizedDescription
                    )
                    throw authError
                }
                if error.errorCode == MirageSyncProtocol.ErrorCode.checksumMismatch.rawValue
                    || error.errorCode == MirageSyncProtocol.ErrorCode.cancelled.rawValue
                    || error.errorCode == MirageSyncProtocol.ErrorCode.authFailed.rawValue {
                    cleanupStaging(stagedDir: prepared.stagedDir, sidecarURL: prepared.sidecarURL)
                }
                sendResultErrorBestEffort(
                    transport: transport,
                    transferID: transferID,
                    errorCode: error.errorCode,
                    message: error.localizedDescription
                )
                throw error
            } catch {
                state.closeActiveHandle()
                if !isAuthorized() {
                    cleanupStaging(stagedDir: prepared.stagedDir, sidecarURL: prepared.sidecarURL)
                    let authError = MirageSyncError.authRejected(
                        status: MirageSyncProtocol.AuthStatus.failed.rawValue,
                        message: L("该设备已从信任列表中移除。")
                    )
                    sendResultErrorBestEffort(
                        transport: transport,
                        transferID: transferID,
                        errorCode: authError.errorCode,
                        message: authError.localizedDescription
                    )
                    throw authError
                }
                if isCancelled() || Task.isCancelled {
                    cleanupStaging(stagedDir: prepared.stagedDir, sidecarURL: prepared.sidecarURL)
                    sendResultErrorBestEffort(
                        transport: transport,
                        transferID: transferID,
                        errorCode: MirageSyncProtocol.ErrorCode.cancelled.rawValue,
                        message: MirageSyncError.cancelled.localizedDescription
                    )
                    throw MirageSyncError.cancelled
                }
                sendResultErrorBestEffort(
                    transport: transport,
                    transferID: transferID,
                    errorCode: MirageSyncProtocol.ErrorCode.io.rawValue,
                    message: error.localizedDescription
                )
                throw error
            }
        } catch {
            if didAcceptOffer && !didInvokeCommit {
                delegate.syncTransferEngine(didAbortTransferID: transferID, error: error)
            }
            throw error
        }
    }

    static func replyPong(transport: MirageSyncTransport, ping: [String: Any]?) {
        let timestamp = ping.flatMap { MirageSyncProtocol.int64Value($0["ts"]) }
            ?? Int64(Date().timeIntervalSince1970 * 1000)
        try? transport.writeJSON(
            type: .pong,
            object: ["ts": NSNumber(value: timestamp)],
            idleTimeout: 5
        )
    }

    // MARK: - Send Helpers

    private static func streamOutgoingFile(
        entry: MirageSyncFileEntry,
        startOffset: UInt64,
        rootDirectory: URL,
        transferID: String,
        totalBytes: UInt64,
        completedBytes: inout UInt64,
        transport: MirageSyncTransport,
        idleTimeout: TimeInterval,
        isCancelled: () -> Bool,
        onProgress: ((UInt64, UInt64, String) -> Void)?
    ) throws {
        let remaining = entry.size - startOffset
        let fileURL = try MirageSyncManifestBuilder.resolveContainedNoLinks(
            root: rootDirectory,
            relativePath: entry.path
        )
        guard MirageSyncManifestBuilder.isRegularFileWithoutSymlink(fileURL.path),
              MirageSyncManifestBuilder.fileSize(at: fileURL) == entry.size else {
            throw MirageSyncError.io("Source file changed during transfer: \(entry.path)")
        }

        try transport.writeJSON(
            type: .fileHeader,
            object: [
                "transferId": transferID,
                "index": entry.index,
                "offset": NSNumber(value: startOffset),
                "length": NSNumber(value: remaining),
            ],
            idleTimeout: idleTimeout,
            isCancelled: isCancelled
        )

        guard remaining > 0 else { return }
        let handle = try FileHandle(forReadingFrom: fileURL)
        defer { try? handle.close() }
        try handle.seek(toOffset: startOffset)
        var cursor = startOffset
        while cursor < entry.size {
            if isCancelled() || Task.isCancelled { throw MirageSyncError.cancelled }
            let toRead = Int(min(UInt64(MirageSyncProtocol.defaultChunkSize), entry.size - cursor))
            let chunk = try handle.read(upToCount: toRead) ?? Data()
            guard !chunk.isEmpty else {
                throw MirageSyncError.io("Unexpected EOF reading \(entry.path)")
            }
            try transport.writeFileChunk(
                fileIndex: entry.index,
                offset: cursor,
                data: chunk,
                idleTimeout: idleTimeout,
                isCancelled: isCancelled
            )
            cursor += UInt64(chunk.count)
            completedBytes += UInt64(chunk.count)
            onProgress?(completedBytes, totalBytes, entry.path)
        }
    }

    private static func awaitControlFrame<T>(
        expectedType: MirageSyncProtocol.FrameType,
        transferID: String,
        transport: MirageSyncTransport,
        timeout: TimeInterval,
        isCancelled: () -> Bool,
        decode: ([String: Any]) throws -> (id: String, model: T)
    ) throws -> T {
        let deadline = ProcessInfo.processInfo.systemUptime + timeout
        while true {
            if isCancelled() || Task.isCancelled { throw MirageSyncError.cancelled }
            let frame = try transport.readFrame(deadline: deadline, isCancelled: isCancelled)
            switch frame.type {
            case .ping:
                replyPong(transport: transport, ping: try? frame.jsonDictionary())
            case .transferCancel:
                throw MirageSyncError.cancelled
            case .error:
                let payload = (try? frame.jsonDictionary()) ?? [:]
                let code = MirageSyncProtocol.nonNullString(payload["code"])
                    ?? MirageSyncProtocol.ErrorCode.protocolError.rawValue
                let message = MirageSyncProtocol.nonNullString(payload["message"]) ?? ""
                throw MirageSyncError.transferFailed(code: code, message: message)
            case expectedType:
                let (receivedID, model) = try decode(try frame.jsonDictionary())
                guard receivedID == transferID else {
                    throw MirageSyncError.protocolError("Mismatched transferId for \(expectedType)")
                }
                return model
            default:
                throw MirageSyncError.protocolError(
                    "Expected 0x\(String(expectedType.rawValue, radix: 16)), "
                        + "got 0x\(String(frame.rawType, radix: 16))"
                )
            }
        }
    }

    // MARK: - Receive State & Helpers

    private struct PreparedReceiveContext {
        let accept: MirageSyncTransferAccept
        let resumeMap: [Int: MirageSyncResumePlan]
        let stagedDir: URL
        let sidecarURL: URL
        let bytesPresent: UInt64
    }

    private struct IncomingStreamState {
        let offer: MirageSyncTransferOffer
        let resumeMap: [Int: MirageSyncResumePlan]
        let stagedDir: URL
        let sidecarURL: URL
        var completedFiles: [Bool]
        var activeIndex: Int?
        var activeCursor: UInt64 = 0
        var activeExpectedEnd: UInt64 = 0
        var activeHandle: FileHandle?
        var totalProgress: UInt64

        init(
            offer: MirageSyncTransferOffer,
            resumeMap: [Int: MirageSyncResumePlan],
            stagedDir: URL,
            sidecarURL: URL,
            initialProgress: UInt64
        ) {
            self.offer = offer
            self.resumeMap = resumeMap
            self.stagedDir = stagedDir
            self.sidecarURL = sidecarURL
            self.totalProgress = initialProgress
            var done = [Bool](repeating: false, count: offer.files.count)
            for entry in offer.files {
                if let plan = resumeMap[entry.index], plan.skip || plan.offset == entry.size {
                    done[entry.index] = true
                }
            }
            self.completedFiles = done
        }

        mutating func closeActiveHandle() {
            try? activeHandle?.close()
            activeHandle = nil
        }

        mutating func beginFile(from header: [String: Any]) throws {
            guard activeIndex == nil else {
                throw MirageSyncError.protocolError("Received FILE_HEADER before previous file finished")
            }
            guard MirageSyncProtocol.nonNullString(header["transferId"]) == offer.transferID,
                  let idx64 = MirageSyncProtocol.int64Value(header["index"]),
                  let index = Int(exactly: idx64),
                  (0..<offer.files.count).contains(index),
                  let offset = MirageSyncProtocol.uint64Value(header["offset"]),
                  let length = MirageSyncProtocol.uint64Value(header["length"]) else {
                throw MirageSyncError.protocolError("Malformed FILE_HEADER")
            }
            let entry = offer.files[index]
            let plan = resumeMap[index]
            let expectedOffset = plan?.offset ?? 0
            guard plan?.skip != true, offset == expectedOffset, offset + length == entry.size else {
                throw MirageSyncError.protocolError("Invalid FILE_HEADER offset or length")
            }

            let target = try MirageSyncTransferEngine.prepareTargetFileNoLinks(
                stagedRoot: stagedDir,
                relativePath: entry.path
            )
            if length == 0 {
                if offset == 0 {
                    FileManager.default.createFile(atPath: target.path, contents: Data())
                } else {
                    guard MirageSyncManifestBuilder.isRegularFileWithoutSymlink(target.path),
                          MirageSyncManifestBuilder.fileSize(at: target) == entry.size else {
                        throw MirageSyncError.io("Staged file missing for resume offset")
                    }
                }
                completedFiles[index] = true
                return
            }

            if !FileManager.default.fileExists(atPath: target.path) {
                FileManager.default.createFile(atPath: target.path, contents: nil)
            }
            let handle = try FileHandle(forUpdating: target)
            if offset == 0 {
                try handle.truncate(atOffset: 0)
            } else {
                let currentEnd = try handle.seekToEnd()
                guard currentEnd >= offset else {
                    try? handle.close()
                    throw MirageSyncError.io("Staged file shorter than resume offset")
                }
                try handle.truncate(atOffset: offset)
                try handle.seek(toOffset: offset)
            }
            activeHandle = handle
            activeIndex = index
            activeCursor = offset
            activeExpectedEnd = entry.size
        }

        mutating func appendChunk(
            _ payload: Data,
            onProgress: ((UInt64, UInt64, String) -> Void)?
        ) throws {
            guard let currentIndex = activeIndex, let handle = activeHandle else {
                throw MirageSyncError.protocolError("FILE_CHUNK without active FILE_HEADER")
            }
            let chunk = try MirageSyncTransport.parseFileChunk(payload)
            guard chunk.fileIndex == currentIndex,
                  chunk.offset == activeCursor,
                  activeCursor + UInt64(chunk.data.count) <= activeExpectedEnd else {
                throw MirageSyncError.protocolError("Unexpected FILE_CHUNK index, offset, or bounds")
            }
            try handle.write(contentsOf: chunk.data)
            activeCursor += UInt64(chunk.data.count)
            totalProgress += UInt64(chunk.data.count)
            onProgress?(totalProgress, offer.totalBytes, offer.files[currentIndex].path)
            if activeCursor == activeExpectedEnd {
                try handle.synchronize()
                try handle.close()
                activeHandle = nil
                completedFiles[currentIndex] = true
                activeIndex = nil
            }
        }
    }

    private static func prepareReceiveContext(
        session: MirageSyncSession,
        offer: MirageSyncTransferOffer,
        stagingRoot: URL,
        delegate: MirageSyncReceiveDelegate,
        didAcceptOffer: inout Bool,
        isAuthorized: () -> Bool,
        isCancelled: () -> Bool,
        idleTimeout: TimeInterval
    ) throws -> PreparedReceiveContext {
        let transport = session.transport
        let transferID = offer.transferID

        do {
            try MirageSyncProtocol.validateOffer(offer)
        } catch {
            sendRejectBestEffort(transport: transport, transferID: transferID, reason: .invalidManifest)
            throw error
        }

        guard isAuthorized() else {
            sendRejectBestEffort(transport: transport, transferID: transferID, reason: .authFailed)
            throw MirageSyncError.authRejected(
                status: MirageSyncProtocol.AuthStatus.failed.rawValue,
                message: L("该设备已从信任列表中移除。")
            )
        }

        guard !MirageSyncManifestBuilder.isSymbolicLink(stagingRoot.path) else {
            sendRejectBestEffort(transport: transport, transferID: transferID, reason: .io)
            throw MirageSyncError.io("Staging root is a symlink")
        }
        try FileManager.default.createDirectory(at: stagingRoot, withIntermediateDirectories: true)

        let stagedDir = Self.stagingDirectory(in: stagingRoot, forTransferID: transferID)
        let sidecarURL = Self.stageSidecarURL(in: stagingRoot, forTransferID: transferID)
        guard !MirageSyncManifestBuilder.isSymbolicLink(stagedDir.path) else {
            sendRejectBestEffort(transport: transport, transferID: transferID, reason: .io)
            throw MirageSyncError.io("Staged directory is a symlink")
        }

        let manifestFingerprint = MirageSyncCrypto.manifestFingerprint(for: offer)
        let expectedSidecar = StageSidecar(
            senderDeviceID: session.remotePeer.deviceID,
            manifestFingerprint: manifestFingerprint
        )
        if FileManager.default.fileExists(atPath: stagedDir.path) {
            let matchesSidecar: Bool
            if let sidecarData = try? Data(contentsOf: sidecarURL),
               let stored = try? JSONDecoder().decode(StageSidecar.self, from: sidecarData),
               stored.senderDeviceID == expectedSidecar.senderDeviceID,
               stored.manifestFingerprint == expectedSidecar.manifestFingerprint {
                matchesSidecar = true
            } else {
                matchesSidecar = false
            }
            if !matchesSidecar {
                cleanupStaging(stagedDir: stagedDir, sidecarURL: sidecarURL)
            }
        }

        let accept = delegate.syncTransferEngine(didReceiveOffer: offer, from: session.remotePeer)
        guard accept.accepted else {
            let reason = accept.reason.isEmpty ? MirageSyncProtocol.ErrorCode.userDeclined.rawValue : accept.reason
            sendRejectRawBestEffort(transport: transport, transferID: transferID, reason: reason)
            throw MirageSyncError.transferFailed(code: reason, message: "")
        }
        didAcceptOffer = true

        guard isAuthorized() else {
            sendRejectBestEffort(transport: transport, transferID: transferID, reason: .authFailed)
            throw MirageSyncError.authRejected(
                status: MirageSyncProtocol.AuthStatus.failed.rawValue,
                message: L("该设备已从信任列表中移除。")
            )
        }

        let resumeMap: [Int: MirageSyncResumePlan]
        do {
            resumeMap = try indexResume(accept: accept, offer: offer)
        } catch {
            sendRejectBestEffort(transport: transport, transferID: transferID, reason: .protocolError)
            throw error
        }

        var bytesNeeded: UInt64 = 0
        var bytesPresent: UInt64 = 0
        for entry in offer.files {
            if let plan = resumeMap[entry.index] {
                if plan.skip {
                    bytesPresent += entry.size
                } else {
                    bytesNeeded += entry.size - plan.offset
                    bytesPresent += plan.offset
                }
            } else {
                bytesNeeded += entry.size
            }
        }

        if let available = availableCapacity(at: stagingRoot),
           available < bytesNeeded + minFreeSpaceBufferBytes {
            sendRejectBestEffort(transport: transport, transferID: transferID, reason: .insufficientSpace)
            throw MirageSyncError.transferFailed(
                code: MirageSyncProtocol.ErrorCode.insufficientSpace.rawValue,
                message: ""
            )
        }

        try FileManager.default.createDirectory(at: stagedDir, withIntermediateDirectories: true)
        if let sidecarData = try? JSONEncoder().encode(expectedSidecar) {
            try? sidecarData.write(to: sidecarURL, options: .atomic)
        }

        do {
            try prepareSkippedFiles(
                offer: offer,
                resumeMap: resumeMap,
                existingDir: delegate.syncTransferEngine(existingDirectoryFor: offer),
                stagedDir: stagedDir,
                isCancelled: { isCancelled() || !isAuthorized() }
            )
        } catch {
            sendRejectBestEffort(transport: transport, transferID: transferID, reason: .io)
            throw MirageSyncError.io("Failed copying deduplicated files: \(error.localizedDescription)")
        }
        _ = idleTimeout

        return PreparedReceiveContext(
            accept: accept,
            resumeMap: resumeMap,
            stagedDir: stagedDir,
            sidecarURL: sidecarURL,
            bytesPresent: bytesPresent
        )
    }

    private static func finalizeCommit(
        commitPayload: [String: Any],
        state: IncomingStreamState,
        session: MirageSyncSession,
        delegate: MirageSyncReceiveDelegate,
        didInvokeCommit: inout Bool,
        isAuthorized: () -> Bool,
        isCancelled: () -> Bool,
        idleTimeout: TimeInterval
    ) throws -> MirageSyncTransferResult {
        guard state.activeIndex == nil else {
            throw MirageSyncError.protocolError("TRANSFER_COMMIT while file still streaming")
        }
        let transferID = state.offer.transferID
        guard MirageSyncProtocol.nonNullString(commitPayload["transferId"]) == transferID else {
            throw MirageSyncError.protocolError("Mismatched commit transferId")
        }
        for (idx, done) in state.completedFiles.enumerated() where !done {
            throw MirageSyncError.protocolError("Missing file before commit: \(state.offer.files[idx].path)")
        }
        try verifyStagedIntegrity(
            offer: state.offer,
            stagedDir: state.stagedDir,
            isCancelled: { isCancelled() || !isAuthorized() }
        )

        guard isAuthorized() else {
            throw MirageSyncError.authRejected(
                status: MirageSyncProtocol.AuthStatus.failed.rawValue,
                message: L("该设备已从信任列表中移除。")
            )
        }

        didInvokeCommit = true
        let savedID = try delegate.syncTransferEngine(
            commitStagedDirectory: state.stagedDir,
            for: state.offer,
            from: session.remotePeer,
            isAuthorized: isAuthorized,
            isCancelled: isCancelled
        )
        cleanupStaging(stagedDir: state.stagedDir, sidecarURL: state.sidecarURL)
        let result = MirageSyncTransferResult(
            transferID: transferID,
            ok: true,
            savedID: savedID,
            errorCode: "",
            message: ""
        )
        try session.transport.writeJSON(
            type: .transferResult,
            object: result.dictionaryRepresentation,
            idleTimeout: idleTimeout,
            isCancelled: isCancelled
        )
        return result
    }

    private static func indexResume(
        accept: MirageSyncTransferAccept,
        offer: MirageSyncTransferOffer
    ) throws -> [Int: MirageSyncResumePlan] {
        var map: [Int: MirageSyncResumePlan] = [:]
        for plan in accept.resume {
            guard (0..<offer.files.count).contains(plan.index) else {
                throw MirageSyncError.protocolError("Resume index out of bounds")
            }
            let entry = offer.files[plan.index]
            guard plan.offset <= entry.size else {
                throw MirageSyncError.protocolError("Resume offset out of bounds")
            }
            map[plan.index] = plan
        }
        return map
    }

    private static func prepareSkippedFiles(
        offer: MirageSyncTransferOffer,
        resumeMap: [Int: MirageSyncResumePlan],
        existingDir: URL?,
        stagedDir: URL,
        isCancelled: () -> Bool
    ) throws {
        for entry in offer.files {
            guard let plan = resumeMap[entry.index], plan.skip else { continue }
            guard let existingDir, MirageSyncManifestBuilder.isPlainDirectory(existingDir.path) else {
                throw MirageSyncError.io("No existing directory available for skipped file: \(entry.path)")
            }
            let src = try MirageSyncManifestBuilder.resolveContainedNoLinks(
                root: existingDir,
                relativePath: entry.path
            )
            let dst = try prepareTargetFileNoLinks(stagedRoot: stagedDir, relativePath: entry.path)
            guard MirageSyncManifestBuilder.isRegularFileWithoutSymlink(src.path),
                  MirageSyncManifestBuilder.fileSize(at: src) == entry.size else {
                throw MirageSyncError.io("Existing file unavailable for skip: \(entry.path)")
            }
            if FileManager.default.fileExists(atPath: dst.path) {
                try FileManager.default.removeItem(at: dst)
            }
            if isCancelled() || Task.isCancelled { throw MirageSyncError.cancelled }
            try FileManager.default.copyItem(at: src, to: dst)
        }
    }

    private static func verifyStagedIntegrity(
        offer: MirageSyncTransferOffer,
        stagedDir: URL,
        isCancelled: () -> Bool
    ) throws {
        for entry in offer.files {
            if isCancelled() || Task.isCancelled { throw MirageSyncError.cancelled }
            let staged = try MirageSyncManifestBuilder.resolveContainedNoLinks(
                root: stagedDir,
                relativePath: entry.path
            )
            guard MirageSyncManifestBuilder.isRegularFileWithoutSymlink(staged.path),
                  MirageSyncManifestBuilder.fileSize(at: staged) == entry.size else {
                throw MirageSyncError.transferFailed(
                    code: MirageSyncProtocol.ErrorCode.checksumMismatch.rawValue,
                    message: ""
                )
            }
            let digest = try MirageSyncManifestBuilder.sha256File(at: staged, isCancelled: isCancelled)
            guard digest == entry.sha256 else {
                throw MirageSyncError.transferFailed(
                    code: MirageSyncProtocol.ErrorCode.checksumMismatch.rawValue,
                    message: ""
                )
            }
        }

        let expectedLower = Set(offer.files.map { $0.path.lowercased() })
        let rootResolved = stagedDir.standardizedFileURL.resolvingSymlinksInPath()
        let rootPrefix = rootResolved.path.hasSuffix("/") ? rootResolved.path : rootResolved.path + "/"
        if let enumerator = FileManager.default.enumerator(
            at: rootResolved,
            includingPropertiesForKeys: [.isSymbolicLinkKey, .isRegularFileKey, .isDirectoryKey],
            options: []
        ) {
            for case let url as URL in enumerator {
                if isCancelled() || Task.isCancelled { throw MirageSyncError.cancelled }
                if MirageSyncManifestBuilder.isSymbolicLink(url.path) {
                    throw MirageSyncError.invalidManifest("Symbolic link not allowed in staging")
                }
                let values = try url.resourceValues(forKeys: [.isSymbolicLinkKey, .isRegularFileKey, .isDirectoryKey])
                if values.isSymbolicLink == true {
                    throw MirageSyncError.invalidManifest("Symbolic link not allowed in staging")
                }
                if values.isDirectory == true { continue }
                guard values.isRegularFile == true else {
                    throw MirageSyncError.invalidManifest("Unsupported special file in staging")
                }
                let itemPath = url.standardizedFileURL.path
                guard itemPath.hasPrefix(rootPrefix) else {
                    throw MirageSyncError.invalidManifest("Staged file escapes root")
                }
                let relative = String(itemPath.dropFirst(rootPrefix.count))
                guard expectedLower.contains(relative.lowercased()) else {
                    throw MirageSyncError.invalidManifest("Unexpected file in staging directory: \(relative)")
                }
            }
        }

        let projectURL = try MirageSyncManifestBuilder.resolveContainedNoLinks(
            root: stagedDir,
            relativePath: "project.json"
        )
        _ = try MirageSyncManifestBuilder.parseProjectJSON(try Data(contentsOf: projectURL))
    }

    private static func prepareTargetFileNoLinks(stagedRoot: URL, relativePath: String) throws -> URL {
        guard MirageSyncProtocol.isSafeRelativePath(relativePath),
              MirageSyncManifestBuilder.isPlainDirectory(stagedRoot.path) else {
            throw MirageSyncError.invalidManifest("Unsafe staged path: \(relativePath)")
        }
        let parts = relativePath.split(separator: "/").map(String.init)
        var current = stagedRoot
        for idx in 0..<(parts.count - 1) {
            current = current.appending(path: parts[idx], directoryHint: .isDirectory)
            if MirageSyncManifestBuilder.isSymbolicLink(current.path) {
                throw MirageSyncError.invalidManifest("Symlink directory not allowed in staging")
            }
            if !FileManager.default.fileExists(atPath: current.path) {
                try FileManager.default.createDirectory(at: current, withIntermediateDirectories: false)
            } else if !MirageSyncManifestBuilder.isPlainDirectory(current.path) {
                throw MirageSyncError.invalidManifest("File collides with directory in staging: \(parts[idx])")
            }
        }
        let target = current.appending(path: parts[parts.count - 1], directoryHint: .notDirectory)
        if MirageSyncManifestBuilder.isSymbolicLink(target.path) {
            throw MirageSyncError.invalidManifest("Symlink target not allowed in staging")
        }
        return target
    }

    private static func cleanupStaging(stagedDir: URL, sidecarURL: URL) {
        try? FileManager.default.removeItem(at: stagedDir)
        try? FileManager.default.removeItem(at: sidecarURL)
    }

    private static func availableCapacity(at url: URL) -> UInt64? {
        let keys: Set<URLResourceKey> = [
            .volumeAvailableCapacityForImportantUsageKey,
            .volumeAvailableCapacityKey,
        ]
        guard let values = try? url.resourceValues(forKeys: keys) else { return nil }
        if let important = values.volumeAvailableCapacityForImportantUsage, important > 0 {
            return UInt64(important)
        }
        if let normal = values.volumeAvailableCapacity, normal > 0 {
            return UInt64(normal)
        }
        return nil
    }

    private static func sendRejectBestEffort(
        transport: MirageSyncTransport,
        transferID: String,
        reason: MirageSyncProtocol.ErrorCode
    ) {
        sendRejectRawBestEffort(transport: transport, transferID: transferID, reason: reason.rawValue)
    }

    private static func sendRejectRawBestEffort(
        transport: MirageSyncTransport,
        transferID: String,
        reason: String
    ) {
        let reject = MirageSyncTransferAccept(
            transferID: transferID,
            accepted: false,
            reason: reason,
            conflictPolicy: .replace,
            resume: []
        )
        try? transport.writeJSON(
            type: .transferAccept,
            object: reject.dictionaryRepresentation,
            idleTimeout: 2
        )
    }

    private static func sendCancelBestEffort(
        transport: MirageSyncTransport,
        transferID: String,
        reason: String
    ) {
        try? transport.writeJSON(
            type: .transferCancel,
            object: [
                "transferId": transferID,
                "reason": reason,
            ],
            idleTimeout: 0.5,
            ignoreInterrupt: true
        )
    }

    private static func sendResultErrorBestEffort(
        transport: MirageSyncTransport,
        transferID: String,
        errorCode: String,
        message: String
    ) {
        let result = MirageSyncTransferResult(
            transferID: transferID,
            ok: false,
            savedID: "",
            errorCode: errorCode,
            message: message
        )
        try? transport.writeJSON(
            type: .transferResult,
            object: result.dictionaryRepresentation,
            idleTimeout: 2
        )
    }
}
