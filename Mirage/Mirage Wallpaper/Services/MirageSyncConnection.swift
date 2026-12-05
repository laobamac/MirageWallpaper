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

enum MirageSyncClient {
    static func connect(
        host: String,
        port: UInt16,
        local: MirageSyncLocalIdentity,
        auth: MirageSyncClientAuthConfig,
        trustStore: MirageSyncTrustStoreProtocol,
        connectTimeoutSeconds: TimeInterval = 10,
        handshakeTimeoutSeconds: TimeInterval = 15
    ) throws -> MirageSyncSession {
        let trimmed = host.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, port > 0 else {
            throw MirageSyncError.io(L("请输入有效的地址与端口（如 192.168.1.25:7895）"))
        }
        let socket = try dialTCP(host: trimmed, port: port, timeoutSeconds: connectTimeoutSeconds)
        do {
            return try MirageSyncHandshake.handshakeAsClient(
                socket: socket,
                local: local,
                auth: auth,
                trustStore: trustStore,
                remoteHost: trimmed,
                remotePort: port,
                timeoutSeconds: handshakeTimeoutSeconds
            )
        } catch {
            Darwin.shutdown(socket, SHUT_RDWR)
            Darwin.close(socket)
            throw error
        }
    }

    private static func dialTCP(host: String, port: UInt16, timeoutSeconds: TimeInterval) throws -> Int32 {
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
                var pfd = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
                let pollMs = Int32(clamping: Int64(max(100, timeoutSeconds * 1000)))
                let pollRc = Darwin.poll(&pfd, 1, pollMs)
                if pollRc > 0 {
                    var soErr: Int32 = 0
                    var soLen = socklen_t(MemoryLayout<Int32>.size)
                    if getsockopt(fd, SOL_SOCKET, SO_ERROR, &soErr, &soLen) == 0, soErr == 0 {
                        if flags >= 0 { _ = fcntl(fd, F_SETFL, flags & ~O_NONBLOCK) }
                        return fd
                    }
                    lastError = POSIXError(POSIXErrorCode(rawValue: soErr) ?? .ECONNREFUSED)
                } else {
                    lastError = POSIXError(
                        pollRc == 0 ? .ETIMEDOUT : (POSIXErrorCode(rawValue: errno) ?? .EIO)
                    )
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

    private let queue = DispatchQueue(label: "cn.laobamac.Mirage.peer-sync-server")
    private let clientQueue = DispatchQueue(
        label: "cn.laobamac.Mirage.peer-sync-clients",
        qos: .userInitiated,
        attributes: .concurrent
    )
    private let stateLock = NSLock()
    private var running = false
    private var boundPortValue: UInt16 = 0

    private var listenerFD: Int32 = -1
    private var listenerSource: DispatchSourceRead?
    private var activeRawSockets = Set<Int32>()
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
        handlers: Handlers = Handlers()
    ) {
        self.identity = identity
        self.trustStore = trustStore
        self.pairingGate = pairingGate
        self.stagingRoot = stagingRoot
        self.delegate = delegate
        self.handlers = handlers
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
        queue.sync {
            let wasRunning = stateLock.withLock { () -> Bool in
                let prev = running
                running = false
                boundPortValue = 0
                return prev
            }
            guard wasRunning || listenerFD >= 0 else { return }
            listenerSource?.cancel()
            listenerSource = nil
            listenerFD = -1

            let sessions = Array(activeSessions.values)
            activeSessions.removeAll()
            let rawFDs = activeRawSockets
            activeRawSockets.removeAll()
            for session in sessions {
                session.close()
            }
            for fd in rawFDs where !sessions.contains(where: { $0.socket == fd }) {
                Darwin.shutdown(fd, SHUT_RDWR)
            }
        }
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
            if activeRawSockets.count >= Self.maxConcurrentClients {
                Darwin.close(client)
                handlers.onEvent?("Rejected connection over concurrency cap from \(remoteIP)")
                continue
            }

            MirageSyncClient.configureConnectedSocket(client)
            let flags = fcntl(client, F_GETFL, 0)
            if flags >= 0 {
                _ = fcntl(client, F_SETFL, flags & ~O_NONBLOCK)
            }

            activeRawSockets.insert(client)
            clientQueue.async { [weak self] in
                self?.handleClient(fd: client, remoteIP: remoteIP)
            }
        }
    }

    private func handleClient(fd: Int32, remoteIP: String) {
        var session: MirageSyncSession?
        defer {
            queue.sync {
                activeRawSockets.remove(fd)
                activeSessions.removeValue(forKey: fd)
            }
            if let session {
                session.close()
            } else {
                Darwin.shutdown(fd, SHUT_RDWR)
                Darwin.close(fd)
            }
        }

        do {
            let established = try MirageSyncHandshake.handshakeAsServer(
                socket: fd,
                remoteIP: remoteIP,
                local: identity,
                trustStore: trustStore,
                gate: pairingGate
            )
            session = established
            queue.sync {
                if isRunning {
                    activeSessions[fd] = established
                }
            }
            handlers.onPeerConnected?(established.remotePeer, established.safetyCode)

            let transport = established.transport
            while isRunning, !established.isClosed {
                let frame = try transport.readFrame()
                switch frame.type {
                case .ping:
                    MirageSyncTransferEngine.replyPong(
                        transport: transport,
                        ping: try? frame.jsonDictionary()
                    )

                case .transferOffer:
                    let offer = try MirageSyncTransferOffer(dictionary: try frame.jsonDictionary())
                    try MirageSyncTransferEngine.receiveTransfer(
                        session: established,
                        offer: offer,
                        stagingRoot: stagingRoot,
                        delegate: delegate,
                        isCancelled: { [weak self] in !(self?.isRunning ?? false) },
                        onProgress: { [weak self] received, total, path in
                            self?.handlers.onTransferProgress?(offer.transferID, received, total, path)
                        }
                    )

                default:
                    try transport.writeJSON(type: .error, object: [
                        "code": MirageSyncProtocol.ErrorCode.protocolError.rawValue,
                        "message": "Unexpected frame 0x\(String(frame.rawType, radix: 16))",
                    ])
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
