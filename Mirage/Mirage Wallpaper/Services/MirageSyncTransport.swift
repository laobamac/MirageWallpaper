//
//  Mirage Wallpaper
//
//  Copyright © 2026 王孝慈. All rights reserved.
//

import Darwin
import Foundation

/// Framed binary/AEAD POSIX socket transport for Mirage Sync Protocol v1.
/// Supports monotonic idle/absolute timeouts and race-free self-pipe cancellation.
final class MirageSyncTransport: @unchecked Sendable {
    struct Frame: Sendable {
        let rawType: UInt8
        let flags: UInt32
        let payload: Data

        var type: MirageSyncProtocol.FrameType? {
            MirageSyncProtocol.FrameType(rawValue: rawType)
        }

        func jsonDictionary() throws -> [String: Any] {
            let raw = try JSONSerialization.jsonObject(with: payload)
            guard let dict = raw as? [String: Any] else {
                throw MirageSyncError.protocolError(
                    "Expected JSON object in frame 0x\(String(rawType, radix: 16))"
                )
            }
            return dict
        }
    }

    struct FileChunk: Sendable {
        let fileIndex: Int
        let offset: UInt64
        let data: Data
    }

    private static let pollSliceMilliseconds: Int32 = 100
    private static let defaultWriteIdleTimeout: TimeInterval = 30

    private let socket: Int32
    private let wakeReadFD: Int32
    private let wakeWriteFD: Int32
    private let socketLock = NSLock()
    private var ioCount = 0
    private var closed = false
    private var socketClosed = false
    private var interrupted = false

    private let readLock = NSLock()
    private let writeLock = NSLock()
    private var cipher: MirageSyncCrypto.DirectionalCipher?

    init(socket: Int32) {
        self.socket = socket
        var fds: [Int32] = [-1, -1]
        if Darwin.pipe(&fds) == 0 {
            self.wakeReadFD = fds[0]
            self.wakeWriteFD = fds[1]
            for fd in fds {
                let flags = fcntl(fd, F_GETFL, 0)
                if flags >= 0 { _ = fcntl(fd, F_SETFL, flags | O_NONBLOCK) }
                let fdFlags = fcntl(fd, F_GETFD, 0)
                if fdFlags >= 0 { _ = fcntl(fd, F_SETFD, fdFlags | FD_CLOEXEC) }
            }
        } else {
            self.wakeReadFD = -1
            self.wakeWriteFD = -1
        }
    }

    deinit {
        close()
        if wakeReadFD >= 0 { Darwin.close(wakeReadFD) }
        if wakeWriteFD >= 0 { Darwin.close(wakeWriteFD) }
    }

    var isClosed: Bool {
        socketLock.withLock { closed }
    }

    func interrupt() {
        let writeFD: Int32 = socketLock.withLock {
            interrupted = true
            return wakeWriteFD
        }
        Self.signalWakePipe(writeFD)
    }

    func close() {
        let (writeFD, fdToShutdown, shouldCloseNow): (Int32, Int32, Bool) = socketLock.withLock {
            let wasClosed = closed
            closed = true
            interrupted = true
            let shutdownFD = wasClosed ? -1 : socket
            let closeNow = !socketClosed && ioCount == 0 && socket >= 0
            if closeNow {
                socketClosed = true
            }
            return (wakeWriteFD, shutdownFD, closeNow)
        }
        Self.signalWakePipe(writeFD)
        if fdToShutdown >= 0 {
            Darwin.shutdown(fdToShutdown, SHUT_RDWR)
            if shouldCloseNow {
                Darwin.close(fdToShutdown)
            }
        }
    }

    func exchangeMagic(
        idleTimeout: TimeInterval? = nil,
        deadline: TimeInterval? = nil,
        isCancelled: () -> Bool = { false }
    ) throws {
        try writeMagic(idleTimeout: idleTimeout, deadline: deadline, isCancelled: isCancelled)
        try readAndVerifyMagic(idleTimeout: idleTimeout, deadline: deadline, isCancelled: isCancelled)
    }

    func writeMagic(
        idleTimeout: TimeInterval? = nil,
        deadline: TimeInterval? = nil,
        isCancelled: () -> Bool = { false }
    ) throws {
        try writeLock.withLock {
            let fd = try beginIO(ignoreInterrupt: false, isCancelled: isCancelled)
            defer { endIO() }
            try writeAll(
                MirageSyncProtocol.magicBytes,
                to: fd,
                idleTimeout: idleTimeout ?? Self.defaultWriteIdleTimeout,
                deadline: deadline,
                isCancelled: isCancelled,
                ignoreInterrupt: false
            )
        }
    }

    func readAndVerifyMagic(
        idleTimeout: TimeInterval? = nil,
        deadline: TimeInterval? = nil,
        isCancelled: () -> Bool = { false }
    ) throws {
        try readLock.withLock {
            let fd = try beginIO(ignoreInterrupt: false, isCancelled: isCancelled)
            defer { endIO() }
            let bytes = try readExact(
                fd: fd,
                count: MirageSyncProtocol.magicBytes.count,
                idleTimeout: idleTimeout,
                deadline: deadline,
                isCancelled: isCancelled
            )
            guard bytes == MirageSyncProtocol.magicBytes else {
                throw MirageSyncError.protocolError("Invalid Mirage Sync protocol preamble")
            }
        }
    }

    func enableEncryption(sendKey: Data, recvKey: Data) throws {
        writeLock.lock()
        readLock.lock()
        defer {
            readLock.unlock()
            writeLock.unlock()
        }
        guard cipher == nil else {
            throw MirageSyncError.protocolError("Transport encryption already enabled")
        }
        cipher = try MirageSyncCrypto.DirectionalCipher(sendKey: sendKey, recvKey: recvKey)
    }

    func writePlainFrame(
        type: MirageSyncProtocol.FrameType,
        payload: Data,
        idleTimeout: TimeInterval? = nil,
        deadline: TimeInterval? = nil,
        isCancelled: () -> Bool = { false }
    ) throws {
        guard !payload.isEmpty, payload.count <= MirageSyncProtocol.maxHandshakeFrame else {
            throw MirageSyncError.protocolError("Invalid plaintext frame size")
        }
        try writeLock.withLock {
            guard cipher == nil else {
                throw MirageSyncError.protocolError("Cannot send plaintext frame after encryption enabled")
            }
            let fd = try beginIO(ignoreInterrupt: false, isCancelled: isCancelled)
            defer { endIO() }
            var frame = Self.buildHeader(bodyLength: UInt32(payload.count), type: type.rawValue, flags: 0)
            frame.append(payload)
            try writeAll(
                frame,
                to: fd,
                idleTimeout: idleTimeout ?? Self.defaultWriteIdleTimeout,
                deadline: deadline,
                isCancelled: isCancelled,
                ignoreInterrupt: false
            )
        }
    }

    func readPlainFrame(
        maximum: Int,
        idleTimeout: TimeInterval? = nil,
        deadline: TimeInterval? = nil,
        isCancelled: () -> Bool = { false }
    ) throws -> Frame {
        try readLock.withLock {
            guard cipher == nil else {
                throw MirageSyncError.protocolError("Cannot read plaintext frame after encryption enabled")
            }
            let fd = try beginIO(ignoreInterrupt: false, isCancelled: isCancelled)
            defer { endIO() }
            let header = try readExact(
                fd: fd,
                count: MirageSyncProtocol.frameHeaderBytes,
                idleTimeout: idleTimeout,
                deadline: deadline,
                isCancelled: isCancelled
            )
            let length = Int(Self.parseBodyLength(header))
            guard length >= 1, length <= maximum else {
                throw MirageSyncError.protocolError("Handshake frame length out of bounds: \(length)")
            }
            let rawType = header[4]
            let flags = Self.parseFlags(header)
            let body = try readExact(
                fd: fd,
                count: length,
                idleTimeout: idleTimeout,
                deadline: deadline,
                isCancelled: isCancelled
            )
            return Frame(rawType: rawType, flags: flags, payload: body)
        }
    }

    func writeJSON(
        type: MirageSyncProtocol.FrameType,
        object: [String: Any],
        idleTimeout: TimeInterval? = nil,
        deadline: TimeInterval? = nil,
        isCancelled: () -> Bool = { false },
        ignoreInterrupt: Bool = false
    ) throws {
        let data = try JSONSerialization.data(withJSONObject: object)
        try writeFrame(
            type: type,
            plaintext: data,
            idleTimeout: idleTimeout,
            deadline: deadline,
            isCancelled: isCancelled,
            ignoreInterrupt: ignoreInterrupt
        )
    }

    func writeFrame(
        type: MirageSyncProtocol.FrameType,
        plaintext: Data,
        idleTimeout: TimeInterval? = nil,
        deadline: TimeInterval? = nil,
        isCancelled: () -> Bool = { false },
        ignoreInterrupt: Bool = false
    ) throws {
        let bodyLength = plaintext.count + MirageSyncProtocol.gcmTagBytes
        let maxFrame = MirageSyncProtocol.maxEncryptedFrameSize(forRawType: type.rawValue)
        guard bodyLength >= MirageSyncProtocol.gcmTagBytes, bodyLength <= maxFrame else {
            throw MirageSyncError.protocolError("Encrypted frame exceeds maximum size: \(bodyLength)")
        }
        try writeLock.withLock {
            guard let active = cipher else {
                throw MirageSyncError.protocolError("Transport encryption not enabled")
            }
            let fd = try beginIO(ignoreInterrupt: ignoreInterrupt, isCancelled: isCancelled)
            defer { endIO() }
            let header = Self.buildHeader(bodyLength: UInt32(bodyLength), type: type.rawValue, flags: 0)
            let encrypted = try active.encrypt(headerAAD: header, plaintext: plaintext)
            var wire = Data(capacity: header.count + encrypted.count)
            wire.append(header)
            wire.append(encrypted)
            try writeAll(
                wire,
                to: fd,
                idleTimeout: idleTimeout ?? Self.defaultWriteIdleTimeout,
                deadline: deadline,
                isCancelled: isCancelled,
                ignoreInterrupt: ignoreInterrupt
            )
        }
    }

    func writeFileChunk(
        fileIndex: Int,
        offset: UInt64,
        data: Data,
        idleTimeout: TimeInterval? = nil,
        deadline: TimeInterval? = nil,
        isCancelled: () -> Bool = { false }
    ) throws {
        guard let rawIndex = UInt32(exactly: fileIndex) else {
            throw MirageSyncError.protocolError("File index out of UInt32 bounds: \(fileIndex)")
        }
        guard !data.isEmpty, data.count <= MirageSyncProtocol.maxChunkSize else {
            throw MirageSyncError.protocolError("Invalid chunk length: \(data.count)")
        }
        var payload = Data(capacity: MirageSyncProtocol.fileChunkPrefixBytes + data.count)
        var idxBE = rawIndex.bigEndian
        var offBE = offset.bigEndian
        withUnsafeBytes(of: &idxBE) { payload.append(contentsOf: $0) }
        withUnsafeBytes(of: &offBE) { payload.append(contentsOf: $0) }
        payload.append(data)
        try writeFrame(
            type: .fileChunk,
            plaintext: payload,
            idleTimeout: idleTimeout,
            deadline: deadline,
            isCancelled: isCancelled
        )
    }

    static func parseFileChunk(_ payload: Data) throws -> FileChunk {
        guard payload.count > MirageSyncProtocol.fileChunkPrefixBytes else {
            throw MirageSyncError.protocolError("Malformed FILE_CHUNK payload")
        }
        let idx = payload.withUnsafeBytes { ptr in
            UInt32(bigEndian: ptr.loadUnaligned(fromByteOffset: 0, as: UInt32.self))
        }
        let offset = payload.withUnsafeBytes { ptr in
            UInt64(bigEndian: ptr.loadUnaligned(fromByteOffset: 4, as: UInt64.self))
        }
        let chunkData = payload.subdata(in: MirageSyncProtocol.fileChunkPrefixBytes..<payload.count)
        return FileChunk(fileIndex: Int(idx), offset: offset, data: chunkData)
    }

    func readFrame(
        idleTimeout: TimeInterval? = nil,
        deadline: TimeInterval? = nil,
        isCancelled: () -> Bool = { false }
    ) throws -> Frame {
        try readLock.withLock {
            guard let active = cipher else {
                throw MirageSyncError.protocolError("Transport encryption not enabled")
            }
            let fd = try beginIO(ignoreInterrupt: false, isCancelled: isCancelled)
            defer { endIO() }
            let header = try readExact(
                fd: fd,
                count: MirageSyncProtocol.frameHeaderBytes,
                idleTimeout: idleTimeout,
                deadline: deadline,
                isCancelled: isCancelled
            )
            let length = Int(Self.parseBodyLength(header))
            let rawType = header[4]
            let maxFrame = MirageSyncProtocol.maxEncryptedFrameSize(forRawType: rawType)
            guard length >= MirageSyncProtocol.gcmTagBytes, length <= maxFrame else {
                throw MirageSyncError.protocolError("Encrypted frame length out of bounds: \(length)")
            }
            let flags = Self.parseFlags(header)
            let body = try readExact(
                fd: fd,
                count: length,
                idleTimeout: idleTimeout,
                deadline: deadline,
                isCancelled: isCancelled
            )
            let plaintext = try active.decrypt(headerAAD: header, ciphertextWithTag: body)
            return Frame(rawType: rawType, flags: flags, payload: plaintext)
        }
    }

    func readFrameExpecting(
        _ expectedType: MirageSyncProtocol.FrameType,
        idleTimeout: TimeInterval? = nil,
        deadline: TimeInterval? = nil,
        isCancelled: () -> Bool = { false }
    ) throws -> Frame {
        let frame = try readFrame(
            idleTimeout: idleTimeout,
            deadline: deadline,
            isCancelled: isCancelled
        )
        guard frame.rawType == expectedType.rawValue else {
            if frame.type == .error, let errorPayload = try? frame.jsonDictionary() {
                let code = MirageSyncProtocol.nonNullString(errorPayload["code"])
                    ?? MirageSyncProtocol.ErrorCode.protocolError.rawValue
                let message = MirageSyncProtocol.nonNullString(errorPayload["message"]) ?? ""
                throw MirageSyncError.transferFailed(code: code, message: message)
            }
            throw MirageSyncError.protocolError(
                "Unexpected frame 0x\(String(frame.rawType, radix: 16)), "
                    + "expected 0x\(String(expectedType.rawValue, radix: 16))"
            )
        }
        return frame
    }

    // MARK: - Socket Ownership & Interruptible Polling

    private func beginIO(ignoreInterrupt: Bool, isCancelled: () -> Bool) throws -> Int32 {
        if !ignoreInterrupt && (isCancelled() || Task.isCancelled) {
            throw MirageSyncError.cancelled
        }
        return try socketLock.withLock {
            if closed || socketClosed || socket < 0 {
                throw MirageSyncError.cancelled
            }
            if !ignoreInterrupt && interrupted {
                throw MirageSyncError.cancelled
            }
            ioCount += 1
            return socket
        }
    }

    private func endIO() {
        let fdToClose: Int32? = socketLock.withLock {
            ioCount -= 1
            if closed && ioCount == 0 && !socketClosed && socket >= 0 {
                socketClosed = true
                return socket
            }
            return nil
        }
        if let fdToClose {
            Darwin.close(fdToClose)
        }
    }

    private static func signalWakePipe(_ writeFD: Int32) {
        guard writeFD >= 0 else { return }
        var byte: UInt8 = 1
        _ = withUnsafePointer(to: &byte) { ptr in
            Darwin.write(writeFD, ptr, 1)
        }
    }

    private func checkCancelOrClosed(ignoreInterrupt: Bool, isCancelled: () -> Bool) throws {
        if !ignoreInterrupt && (isCancelled() || Task.isCancelled) {
            throw MirageSyncError.cancelled
        }
        let aborted = socketLock.withLock {
            closed || (!ignoreInterrupt && interrupted)
        }
        if aborted {
            throw MirageSyncError.cancelled
        }
    }

    private static func effectiveLimit(idleDeadline: TimeInterval?, absoluteDeadline: TimeInterval?) -> TimeInterval? {
        switch (idleDeadline, absoluteDeadline) {
        case (.some(let idle), .some(let abs)): return min(idle, abs)
        case (.some(let idle), .none): return idle
        case (.none, .some(let abs)): return abs
        case (.none, .none): return nil
        }
    }

    private func pollWait(
        fd: Int32,
        events: Int16,
        idleDeadline: TimeInterval?,
        absoluteDeadline: TimeInterval?,
        isCancelled: () -> Bool,
        ignoreInterrupt: Bool
    ) throws {
        while true {
            try checkCancelOrClosed(ignoreInterrupt: ignoreInterrupt, isCancelled: isCancelled)
            var timeoutMs = Self.pollSliceMilliseconds
            if let limit = Self.effectiveLimit(idleDeadline: idleDeadline, absoluteDeadline: absoluteDeadline) {
                let remaining = limit - ProcessInfo.processInfo.systemUptime
                guard remaining > 0 else {
                    throw MirageSyncError.io(L("等待对端响应超时"))
                }
                let remainingMs = Int32(clamping: Int64(ceil(remaining * 1000)))
                timeoutMs = max(1, min(Self.pollSliceMilliseconds, remainingMs))
            }

            var pfds: [pollfd] = [pollfd(fd: fd, events: events, revents: 0)]
            if !ignoreInterrupt && wakeReadFD >= 0 {
                pfds.append(pollfd(fd: wakeReadFD, events: Int16(POLLIN), revents: 0))
            }

            let rc = pfds.withUnsafeMutableBufferPointer { buf in
                Darwin.poll(buf.baseAddress, nfds_t(buf.count), timeoutMs)
            }
            if rc < 0 {
                let code = errno
                if code == EINTR { continue }
                throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO)
            }
            if !ignoreInterrupt && pfds.count > 1 && (pfds[1].revents & Int16(POLLIN)) != 0 {
                throw MirageSyncError.cancelled
            }
            try checkCancelOrClosed(ignoreInterrupt: ignoreInterrupt, isCancelled: isCancelled)
            if rc == 0 {
                continue
            }
            let rev = pfds[0].revents
            if (rev & Int16(POLLNVAL)) != 0 {
                throw MirageSyncError.io(L("连接已关闭"))
            }
            if (rev & (events | Int16(POLLERR) | Int16(POLLHUP))) != 0 {
                return
            }
        }
    }

    private func readExact(
        fd: Int32,
        count: Int,
        idleTimeout: TimeInterval?,
        deadline: TimeInterval?,
        isCancelled: () -> Bool
    ) throws -> Data {
        if let idleTimeout, (!idleTimeout.isFinite || idleTimeout < 0) {
            throw POSIXError(.EINVAL)
        }
        var result = Data(count: count)
        var received = 0
        var idleDeadline = idleTimeout.map { ProcessInfo.processInfo.systemUptime + $0 }
        try result.withUnsafeMutableBytes { raw in
            guard let base = raw.baseAddress else { return }
            while received < count {
                try checkCancelOrClosed(ignoreInterrupt: false, isCancelled: isCancelled)
                let amount = Darwin.recv(fd, base.advanced(by: received), count - received, MSG_DONTWAIT)
                if amount > 0 {
                    received += amount
                    if let idleTimeout {
                        idleDeadline = ProcessInfo.processInfo.systemUptime + idleTimeout
                    }
                    continue
                }
                if amount == 0 {
                    throw MirageSyncError.io(L("连接已关闭"))
                }
                let code = errno
                if code == EINTR { continue }
                if code == EAGAIN || code == EWOULDBLOCK {
                    try pollWait(
                        fd: fd,
                        events: Int16(POLLIN),
                        idleDeadline: idleDeadline,
                        absoluteDeadline: deadline,
                        isCancelled: isCancelled,
                        ignoreInterrupt: false
                    )
                    continue
                }
                throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO)
            }
        }
        return result
    }

    private func writeAll(
        _ data: Data,
        to fd: Int32,
        idleTimeout: TimeInterval,
        deadline: TimeInterval?,
        isCancelled: () -> Bool,
        ignoreInterrupt: Bool
    ) throws {
        guard idleTimeout.isFinite, idleTimeout > 0 else {
            throw POSIXError(.EINVAL)
        }
        var sent = 0
        var idleDeadline = ProcessInfo.processInfo.systemUptime + idleTimeout
        try data.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            while sent < data.count {
                try checkCancelOrClosed(ignoreInterrupt: ignoreInterrupt, isCancelled: isCancelled)
                let amount = Darwin.send(fd, base.advanced(by: sent), data.count - sent, MSG_DONTWAIT)
                if amount > 0 {
                    sent += amount
                    idleDeadline = ProcessInfo.processInfo.systemUptime + idleTimeout
                    continue
                }
                if amount == 0 {
                    throw POSIXError(.EPIPE)
                }
                let code = errno
                if code == EINTR { continue }
                if code == EAGAIN || code == EWOULDBLOCK {
                    try pollWait(
                        fd: fd,
                        events: Int16(POLLOUT),
                        idleDeadline: idleDeadline,
                        absoluteDeadline: deadline,
                        isCancelled: isCancelled,
                        ignoreInterrupt: ignoreInterrupt
                    )
                    continue
                }
                throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO)
            }
        }
    }

    private static func buildHeader(bodyLength: UInt32, type: UInt8, flags: UInt32) -> Data {
        var header = Data(count: 8)
        header[0] = UInt8((bodyLength >> 24) & 0xFF)
        header[1] = UInt8((bodyLength >> 16) & 0xFF)
        header[2] = UInt8((bodyLength >> 8) & 0xFF)
        header[3] = UInt8(bodyLength & 0xFF)
        header[4] = type
        header[5] = UInt8((flags >> 16) & 0xFF)
        header[6] = UInt8((flags >> 8) & 0xFF)
        header[7] = UInt8(flags & 0xFF)
        return header
    }

    private static func parseBodyLength(_ header: Data) -> UInt32 {
        (UInt32(header[0]) << 24)
            | (UInt32(header[1]) << 16)
            | (UInt32(header[2]) << 8)
            | UInt32(header[3])
    }

    private static func parseFlags(_ header: Data) -> UInt32 {
        (UInt32(header[5]) << 16)
            | (UInt32(header[6]) << 8)
            | UInt32(header[7])
    }
}
