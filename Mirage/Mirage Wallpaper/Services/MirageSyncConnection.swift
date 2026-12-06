//
//  Mirage Wallpaper
//
//  Copyright © 2026 王孝慈. All rights reserved.
//

import Darwin
import Foundation

// MARK: - Endpoint Parser

enum MirageSyncEndpointParser {
    static func parseHostPort(
        _ input: String,
        defaultPort: UInt16 = MirageSyncProtocol.defaultPort
    ) throws -> (host: String, port: UInt16) {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw MirageSyncError.io(L("请输入有效的地址与端口（如 192.168.1.25:7895）"))
        }

        if trimmed.hasPrefix("[") {
            guard let closeBracket = trimmed.firstIndex(of: "]") else {
                throw MirageSyncError.io(L("请输入有效的地址与端口（如 192.168.1.25:7895）"))
            }
            let host = String(trimmed[trimmed.index(after: trimmed.startIndex)..<closeBracket])
            let remainder = trimmed[trimmed.index(after: closeBracket)...]
            guard !host.isEmpty else {
                throw MirageSyncError.io(L("请输入有效的地址与端口（如 192.168.1.25:7895）"))
            }
            if remainder.isEmpty {
                return (host, defaultPort)
            }
            guard remainder.hasPrefix(":"),
                  let port = parsePort(String(remainder.dropFirst())) else {
                throw MirageSyncError.io(L("请输入有效的地址与端口（如 192.168.1.25:7895）"))
            }
            return (host, port)
        }

        let colons = trimmed.reduce(into: 0) { count, ch in if ch == ":" { count += 1 } }
        if colons == 0 {
            return (trimmed, defaultPort)
        }
        if colons == 1, let separator = trimmed.firstIndex(of: ":") {
            let host = String(trimmed[..<separator]).trimmingCharacters(in: .whitespaces)
            let portText = String(trimmed[trimmed.index(after: separator)...])
            guard !host.isEmpty, let port = parsePort(portText) else {
                throw MirageSyncError.io(L("请输入有效的地址与端口（如 192.168.1.25:7895）"))
            }
            return (host, port)
        }
        return (trimmed, defaultPort)
    }

    private static func parsePort(_ raw: String) -> UInt16? {
        guard let value = UInt16(raw), value > 0 else { return nil }
        return value
    }
}

// MARK: - Client

enum MirageSyncPeerProbeResult: Sendable, Equatable {
    case reachable(MirageSyncDiscoveredPeer)
    case unreachable
    case authRejected(status: String)
}

enum MirageSyncClient {
    static func probeTrustedPeer(
        _ peer: MirageSyncTrustedPeer,
        local: MirageSyncLocalIdentity,
        trustStore: MirageSyncTrustStoreProtocol,
        connectTimeoutSeconds: TimeInterval = 1.5,
        handshakeTimeoutSeconds: TimeInterval = 2.0,
        isCancelled: () -> Bool = { false }
    ) -> MirageSyncPeerProbeResult {
        let host = peer.lastHost.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !host.isEmpty, peer.lastPort > 0 else {
            return .unreachable
        }
        do {
            let session = try connect(
                host: host,
                port: peer.lastPort,
                local: local,
                auth: .trusted(expectedServerDeviceID: peer.deviceID),
                trustStore: trustStore,
                connectTimeoutSeconds: connectTimeoutSeconds,
                handshakeTimeoutSeconds: handshakeTimeoutSeconds,
                isCancelled: isCancelled
            )
            let remote = session.remotePeer
            session.close()
            let caps = remote.capabilities.isEmpty ? peer.capabilities : remote.capabilities
            return .reachable(MirageSyncDiscoveredPeer(
                serviceName: "saved-\(remote.deviceID)",
                deviceID: remote.deviceID,
                name: remote.deviceName,
                platform: remote.platform,
                capabilities: caps,
                host: host,
                port: peer.lastPort
            ))
        } catch MirageSyncError.authRejected(let status, _) {
            return .authRejected(status: status)
        } catch {
            return .unreachable
        }
    }

    static func connect(
        host: String,
        port: UInt16,
        local: MirageSyncLocalIdentity,
        auth: MirageSyncClientAuthConfig,
        trustStore: MirageSyncTrustStoreProtocol,
        connectTimeoutSeconds: TimeInterval = 10,
        handshakeTimeoutSeconds: TimeInterval = 15,
        isCancelled: () -> Bool = { false }
    ) throws -> MirageSyncSession {
        if isCancelled() || Task.isCancelled {
            throw MirageSyncError.cancelled
        }
        let trimmed = host.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, port > 0 else {
            throw MirageSyncError.io(L("请输入有效的地址与端口（如 192.168.1.25:7895）"))
        }
        let socket = try dialTCP(
            host: trimmed,
            port: port,
            timeoutSeconds: connectTimeoutSeconds,
            isCancelled: isCancelled
        )
        let transport = MirageSyncTransport(socket: socket)
        return try MirageSyncHandshake.handshakeAsClient(
            socket: socket,
            transport: transport,
            local: local,
            auth: auth,
            trustStore: trustStore,
            remoteHost: trimmed,
            remotePort: port,
            timeoutSeconds: handshakeTimeoutSeconds,
            isCancelled: isCancelled
        )
    }

    private static func dialTCP(
        host: String,
        port: UInt16,
        timeoutSeconds: TimeInterval,
        isCancelled: () -> Bool
    ) throws -> Int32 {
        var hints = addrinfo()
        hints.ai_family = AF_UNSPEC
        hints.ai_socktype = SOCK_STREAM
        var result: UnsafeMutablePointer<addrinfo>?
        let status = getaddrinfo(host, String(port), &hints, &result)
        guard status == 0, let first = result else {
            throw MirageSyncError.io(
                L("无法解析目标地址 %@：%@", host, String(cString: gai_strerror(status)))
            )
        }
        defer { freeaddrinfo(first) }

        var lastError: Error = POSIXError(.ECONNREFUSED)
        var current: UnsafeMutablePointer<addrinfo>? = first
        while let info = current {
            defer { current = info.pointee.ai_next }
            if isCancelled() || Task.isCancelled {
                throw MirageSyncError.cancelled
            }
            let fd = Darwin.socket(info.pointee.ai_family, info.pointee.ai_socktype, info.pointee.ai_protocol)
            if fd < 0 {
                lastError = POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
                continue
            }
            configureConnectedSocket(fd)

            let flags = fcntl(fd, F_GETFL, 0)
            if flags >= 0 {
                _ = fcntl(fd, F_SETFL, flags | O_NONBLOCK)
            }
            let rc = Darwin.connect(fd, info.pointee.ai_addr, info.pointee.ai_addrlen)
            if rc == 0 {
                if flags >= 0 { _ = fcntl(fd, F_SETFL, flags & ~O_NONBLOCK) }
                return fd
            }
            if errno == EINPROGRESS {
                let deadline = ProcessInfo.processInfo.systemUptime + max(0.1, timeoutSeconds)
                while true {
                    if isCancelled() || Task.isCancelled {
                        Darwin.close(fd)
                        throw MirageSyncError.cancelled
                    }
                    let remaining = deadline - ProcessInfo.processInfo.systemUptime
                    if remaining <= 0 {
                        lastError = POSIXError(.ETIMEDOUT)
                        break
                    }
                    let sliceMs = Int32(clamping: Int64(ceil(min(0.1, remaining) * 1000)))
                    var pfd = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
                    let pollRc = Darwin.poll(&pfd, 1, max(1, sliceMs))
                    if pollRc < 0 {
                        let code = errno
                        if code == EINTR { continue }
                        lastError = POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO)
                        break
                    }
                    if pollRc == 0 {
                        continue
                    }
                    var soErr: Int32 = 0
                    var soLen = socklen_t(MemoryLayout<Int32>.size)
                    if getsockopt(fd, SOL_SOCKET, SO_ERROR, &soErr, &soLen) == 0, soErr == 0 {
                        if flags >= 0 { _ = fcntl(fd, F_SETFL, flags & ~O_NONBLOCK) }
                        return fd
                    }
                    lastError = POSIXError(POSIXErrorCode(rawValue: soErr) ?? .ECONNREFUSED)
                    break
                }
            } else {
                lastError = POSIXError(POSIXErrorCode(rawValue: errno) ?? .ECONNREFUSED)
            }
            Darwin.close(fd)
        }
        throw lastError
    }

    fileprivate static func configureConnectedSocket(_ fd: Int32) {
        var yes: Int32 = 1
        let optionSize = socklen_t(MemoryLayout<Int32>.size)
        _ = setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &yes, optionSize)
        _ = setsockopt(fd, IPPROTO_TCP, TCP_NODELAY, &yes, optionSize)
        _ = setsockopt(fd, SOL_SOCKET, SO_KEEPALIVE, &yes, optionSize)
    }
}

// MARK: - Server

final class MirageSyncServer: @unchecked Sendable {
    struct Handlers: Sendable {
        var onPeerConnected: (@Sendable (MirageSyncPeerInfo, String) -> Void)?
        var onTransferProgress: (@Sendable (String, UInt64, UInt64, String) -> Void)?
        var onEvent: (@Sendable (String) -> Void)?

        init(
            onPeerConnected: (@Sendable (MirageSyncPeerInfo, String) -> Void)? = nil,
            onTransferProgress: (@Sendable (String, UInt64, UInt64, String) -> Void)? = nil,
            onEvent: (@Sendable (String) -> Void)? = nil
        ) {
            self.onPeerConnected = onPeerConnected
            self.onTransferProgress = onTransferProgress
            self.onEvent = onEvent
        }
    }

    private static let maxConcurrentClients = 16

    private let identity: MirageSyncLocalIdentity
    private let trustStore: MirageSyncTrustStoreProtocol
    private let pairingGate: MirageSyncPairingGate
    private let stagingRoot: URL
    private let delegate: MirageSyncReceiveDelegate
    private let handlers: Handlers
    private let sessionIdleTimeout: TimeInterval
    private let transferTimeouts: MirageSyncTransferEngine.Timeouts

    private let queue = DispatchQueue(label: "cn.laobamac.Mirage.peer-sync-server")
    private let clientQueue = DispatchQueue(
        label: "cn.laobamac.Mirage.peer-sync-clients",
        qos: .userInitiated,
        attributes: .concurrent
    )
    private let stateLock = NSLock()
    private let sessionLock = NSLock()
    private var running = false
    private var boundPortValue: UInt16 = 0

    private var listenerFD: Int32 = -1
    private var listenerSource: DispatchSourceRead?
    private var activeTransports: [Int32: MirageSyncTransport] = [:]
    private var activeSessions: [Int32: MirageSyncSession] = [:]

    var boundPort: UInt16 {
        stateLock.withLock { boundPortValue }
    }

    var isRunning: Bool {
        stateLock.withLock { running }
    }

    init(
        identity: MirageSyncLocalIdentity,
        trustStore: MirageSyncTrustStoreProtocol,
        pairingGate: MirageSyncPairingGate,
        stagingRoot: URL,
        delegate: MirageSyncReceiveDelegate,
        handlers: Handlers = Handlers(),
        sessionIdleTimeout: TimeInterval = 300,
        transferTimeouts: MirageSyncTransferEngine.Timeouts = .default
    ) {
        self.identity = identity
        self.trustStore = trustStore
        self.pairingGate = pairingGate
        self.stagingRoot = stagingRoot
        self.delegate = delegate
        self.handlers = handlers
        self.sessionIdleTimeout = sessionIdleTimeout
        self.transferTimeouts = transferTimeouts
    }

    deinit {
        stop()
    }

    func start(port: UInt16, loopbackOnly: Bool) throws {
        try queue.sync {
            guard !isRunning else { throw MirageSyncError.protocolError("Server already running") }
            let fd = Darwin.socket(AF_INET, SOCK_STREAM, 0)
            guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
            do {
                var yes: Int32 = 1
                let optionSize = socklen_t(MemoryLayout<Int32>.size)
                _ = setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &yes, optionSize)
                _ = setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &yes, optionSize)

                var addr = sockaddr_in()
                addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
                addr.sin_family = sa_family_t(AF_INET)
                addr.sin_port = port.bigEndian
                addr.sin_addr = in_addr(s_addr: loopbackOnly ? inet_addr("127.0.0.1") : INADDR_ANY)
                let bindRc = withUnsafePointer(to: &addr) { ptr in
                    ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                        Darwin.bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
                    }
                }
                guard bindRc == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
                guard Darwin.listen(fd, SOMAXCONN) == 0 else {
                    throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
                }

                var boundAddr = sockaddr_in()
                var boundLen = socklen_t(MemoryLayout<sockaddr_in>.size)
                _ = withUnsafeMutablePointer(to: &boundAddr) { ptr in
                    ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                        Darwin.getsockname(fd, $0, &boundLen)
                    }
                }
                let resolvedPort = UInt16(bigEndian: boundAddr.sin_port)

                let flags = fcntl(fd, F_GETFL, 0)
                guard flags >= 0, fcntl(fd, F_SETFL, flags | O_NONBLOCK) == 0 else {
                    throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
                }

                let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
                source.setEventHandler { [weak self] in self?.acceptPendingConnections() }
                source.setCancelHandler { Darwin.close(fd) }
                listenerFD = fd
                listenerSource = source
                stateLock.withLock {
                    running = true
                    boundPortValue = resolvedPort
                }
                source.resume()
            } catch {
                Darwin.close(fd)
                throw error
            }
        }
    }

    func stop() {
        let (transports, sessions): ([MirageSyncTransport], [MirageSyncSession]) = queue.sync {
            let wasRunning = stateLock.withLock { () -> Bool in
                let prev = running
                running = false
                boundPortValue = 0
                return prev
            }
            if wasRunning || listenerFD >= 0 {
                listenerSource?.cancel()
                listenerSource = nil
                listenerFD = -1
            }
            return sessionLock.withLock {
                let t = Array(activeTransports.values)
                let s = Array(activeSessions.values)
                activeTransports.removeAll()
                activeSessions.removeAll()
                return (t, s)
            }
        }
        for session in sessions {
            session.close()
        }
        for transport in transports {
            transport.close()
        }
        MirageSyncLibraryIngestor.synchronizeRevocationBoundary()
    }

    func isPeerStillTrusted(_ peer: MirageSyncPeerInfo) -> Bool {
        trustStore.isTrusted(
            deviceID: peer.deviceID,
            fingerprintHex: peer.fingerprintHex,
            generation: 0
        )
    }

    func isSessionStillTrusted(_ session: MirageSyncSession) -> Bool {
        trustStore.isTrusted(
            deviceID: session.remotePeer.deviceID,
            fingerprintHex: session.remotePeer.fingerprintHex,
            generation: session.trustGeneration
        )
    }

    func disconnectPeer(deviceID: String) {
        let matching: [MirageSyncSession] = sessionLock.withLock {
            var found: [MirageSyncSession] = []
            for (fd, session) in activeSessions where session.remotePeer.deviceID == deviceID {
                found.append(session)
                activeSessions.removeValue(forKey: fd)
                activeTransports.removeValue(forKey: fd)
            }
            return found
        }
        for session in matching {
            session.close()
        }
        MirageSyncLibraryIngestor.synchronizeRevocationBoundary()
    }

    private func acceptPendingConnections() {
        guard listenerFD >= 0 else { return }
        while isRunning {
            var addr = sockaddr_in()
            var len = socklen_t(MemoryLayout<sockaddr_in>.size)
            let client = withUnsafeMutablePointer(to: &addr) { ptr in
                ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    Darwin.accept(listenerFD, $0, &len)
                }
            }
            if client < 0 {
                if errno == EINTR { continue }
                return
            }

            let remoteIP = Self.resolveNumericIP(from: &addr, length: len)
            if pairingGate.isIPLockedOut(remoteIP) {
                Darwin.close(client)
                handlers.onEvent?("Rejected locked-out peer: \(remoteIP)")
                continue
            }

            MirageSyncClient.configureConnectedSocket(client)
            let flags = fcntl(client, F_GETFL, 0)
            if flags >= 0 {
                _ = fcntl(client, F_SETFL, flags & ~O_NONBLOCK)
            }

            let transport = MirageSyncTransport(socket: client)
            let accepted = sessionLock.withLock { () -> Bool in
                guard isRunning, activeTransports.count < Self.maxConcurrentClients else {
                    return false
                }
                activeTransports[client] = transport
                return true
            }
            guard accepted else {
                transport.close()
                handlers.onEvent?("Rejected connection over concurrency cap from \(remoteIP)")
                continue
            }

            clientQueue.async { [weak self] in
                self?.handleClient(fd: client, transport: transport, remoteIP: remoteIP)
            }
        }
    }

    private func handleClient(fd: Int32, transport: MirageSyncTransport, remoteIP: String) {
        var session: MirageSyncSession?
        defer {
            sessionLock.withLock {
                activeTransports.removeValue(forKey: fd)
                activeSessions.removeValue(forKey: fd)
            }
            if let session {
                session.close()
            } else {
                transport.close()
            }
        }

        do {
            let established = try MirageSyncHandshake.handshakeAsServer(
                socket: fd,
                transport: transport,
                remoteIP: remoteIP,
                local: identity,
                trustStore: trustStore,
                gate: pairingGate,
                isCancelled: { [weak self] in !(self?.isRunning ?? false) }
            )
            session = established
            let registered = sessionLock.withLock { () -> Bool in
                guard isRunning else { return false }
                activeSessions[fd] = established
                return true
            }
            guard registered, isSessionStillTrusted(established) else {
                established.close()
                return
            }
            handlers.onPeerConnected?(established.remotePeer, established.safetyCode)

            while isRunning, !established.isClosed, isSessionStillTrusted(established) {
                let frame = try transport.readFrame(
                    idleTimeout: sessionIdleTimeout,
                    isCancelled: { [weak self] in
                        guard let self, self.isRunning, !established.isClosed else { return true }
                        return !self.isSessionStillTrusted(established)
                    }
                )
                switch frame.type {
                case .ping:
                    MirageSyncTransferEngine.replyPong(
                        transport: transport,
                        ping: try? frame.jsonDictionary()
                    )

                case .transferOffer:
                    let offerDict = try frame.jsonDictionary()
                    guard isSessionStillTrusted(established) else {
                        let offerID = MirageSyncProtocol.nonNullString(offerDict["transferId"]) ?? ""
                        let reject = MirageSyncTransferAccept(
                            transferID: offerID,
                            accepted: false,
                            reason: MirageSyncProtocol.ErrorCode.authFailed.rawValue,
                            conflictPolicy: .replace,
                            resume: []
                        )
                        try? transport.writeJSON(
                            type: .transferAccept,
                            object: reject.dictionaryRepresentation,
                            idleTimeout: 2
                        )
                        return
                    }
                    let offer = try MirageSyncTransferOffer(dictionary: offerDict)
                    try MirageSyncTransferEngine.receiveTransfer(
                        session: established,
                        offer: offer,
                        stagingRoot: stagingRoot,
                        delegate: delegate,
                        isAuthorized: { [weak self] in
                            self?.isSessionStillTrusted(established) ?? false
                        },
                        isCancelled: { [weak self] in
                            !(self?.isRunning ?? false) || established.isClosed
                        },
                        timeouts: transferTimeouts,
                        onProgress: { [weak self] received, total, path in
                            self?.handlers.onTransferProgress?(offer.transferID, received, total, path)
                        }
                    )

                default:
                    try transport.writeJSON(
                        type: .error,
                        object: [
                            "code": MirageSyncProtocol.ErrorCode.protocolError.rawValue,
                            "message": "Unexpected frame 0x\(String(frame.rawType, radix: 16))",
                        ],
                        idleTimeout: 2
                    )
                }
            }
        } catch {
            if isRunning {
                handlers.onEvent?("Peer session ended (\(remoteIP)): \(error.localizedDescription)")
            }
        }
    }

    private static func resolveNumericIP(from addr: inout sockaddr_in, length: socklen_t) -> String {
        var hostBuf = [CChar](repeating: 0, count: Int(NI_MAXHOST))
        let status = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                getnameinfo($0, length, &hostBuf, socklen_t(hostBuf.count), nil, 0, NI_NUMERICHOST)
            }
        }
        return status == 0 ? String(cString: hostBuf) : "unknown"
    }
}
