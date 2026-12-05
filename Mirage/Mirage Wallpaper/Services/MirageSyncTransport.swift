//
//  Mirage Wallpaper
//
//  Copyright © 2026 王孝慈. All rights reserved.
//

import Darwin
import Foundation

/// Framed binary/AEAD POSIX socket transport for Mirage Sync Protocol v1.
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

    private let socket: Int32
    private let readLock = NSLock()
    private let writeLock = NSLock()
    private var cipher: MirageSyncCrypto.DirectionalCipher?

    init(socket: Int32) {
        self.socket = socket
    }

    func setReadTimeout(seconds: TimeInterval) throws {
        try readLock.withLock {
            try Self.applyReceiveTimeout(socket: socket, seconds: seconds)
        }
    }

    func exchangeMagic() throws {
        try writeMagic()
        try readAndVerifyMagic()
    }

    func writeMagic() throws {
        try writeLock.withLock {
            try MobileSocketIO.writeAll(MirageSyncProtocol.magicBytes, to: socket)
        }
    }

    func readAndVerifyMagic() throws {
        try readLock.withLock {
            let bytes = try readExact(count: MirageSyncProtocol.magicBytes.count)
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

    func writePlainFrame(type: MirageSyncProtocol.FrameType, payload: Data) throws {
        guard !payload.isEmpty, payload.count <= MirageSyncProtocol.maxHandshakeFrame else {
            throw MirageSyncError.protocolError("Invalid plaintext frame size")
        }
        try writeLock.withLock {
            guard cipher == nil else {
                throw MirageSyncError.protocolError("Cannot send plaintext frame after encryption enabled")
            }
            var frame = Self.buildHeader(bodyLength: UInt32(payload.count), type: type.rawValue, flags: 0)
            frame.append(payload)
            try MobileSocketIO.writeAll(frame, to: socket)
        }
    }

    func readPlainFrame(maximum: Int) throws -> Frame {
        try readLock.withLock {
            guard cipher == nil else {
                throw MirageSyncError.protocolError("Cannot read plaintext frame after encryption enabled")
            }
            let header = try readExact(count: MirageSyncProtocol.frameHeaderBytes)
            let length = Int(Self.parseBodyLength(header))
            guard length >= 1, length <= maximum else {
                throw MirageSyncError.protocolError("Handshake frame length out of bounds: \(length)")
            }
            let rawType = header[4]
            let flags = Self.parseFlags(header)
            let body = try readExact(count: length)
            return Frame(rawType: rawType, flags: flags, payload: body)
        }
    }

    func writeJSON(type: MirageSyncProtocol.FrameType, object: [String: Any]) throws {
        let data = try JSONSerialization.data(withJSONObject: object)
        try writeFrame(type: type, plaintext: data)
    }

    func writeFrame(type: MirageSyncProtocol.FrameType, plaintext: Data) throws {
        let bodyLength = plaintext.count + MirageSyncProtocol.gcmTagBytes
        guard bodyLength >= MirageSyncProtocol.gcmTagBytes,
              bodyLength <= MirageSyncProtocol.maxEncryptedFrame else {
            throw MirageSyncError.protocolError("Encrypted frame exceeds maximum size: \(bodyLength)")
        }
        try writeLock.withLock {
            guard let active = cipher else {
                throw MirageSyncError.protocolError("Transport encryption not enabled")
            }
            let header = Self.buildHeader(bodyLength: UInt32(bodyLength), type: type.rawValue, flags: 0)
            let encrypted = try active.encrypt(headerAAD: header, plaintext: plaintext)
            var wire = Data(capacity: header.count + encrypted.count)
            wire.append(header)
            wire.append(encrypted)
            try MobileSocketIO.writeAll(wire, to: socket)
        }
    }

    func writeFileChunk(fileIndex: Int, offset: UInt64, data: Data) throws {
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
        try writeFrame(type: .fileChunk, plaintext: payload)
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

    func readFrame() throws -> Frame {
        try readLock.withLock {
            guard let active = cipher else {
                throw MirageSyncError.protocolError("Transport encryption not enabled")
            }
            let header = try readExact(count: MirageSyncProtocol.frameHeaderBytes)
            let length = Int(Self.parseBodyLength(header))
            guard length >= MirageSyncProtocol.gcmTagBytes,
                  length <= MirageSyncProtocol.maxEncryptedFrame else {
                throw MirageSyncError.protocolError("Encrypted frame length out of bounds: \(length)")
            }
            let rawType = header[4]
            let flags = Self.parseFlags(header)
            let body = try readExact(count: length)
            let plaintext = try active.decrypt(headerAAD: header, ciphertextWithTag: body)
            return Frame(rawType: rawType, flags: flags, payload: plaintext)
        }
    }

    func readFrameExpecting(_ expectedType: MirageSyncProtocol.FrameType) throws -> Frame {
        let frame = try readFrame()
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

    private func readExact(count: Int) throws -> Data {
        var result = Data(count: count)
        var received = 0
        try result.withUnsafeMutableBytes { raw in
            guard let base = raw.baseAddress else { return }
            while received < count {
                let amount = Darwin.recv(socket, base.advanced(by: received), count - received, 0)
                if amount == 0 {
                    throw MirageSyncError.io(L("连接已关闭"))
                }
                if amount < 0 {
                    let code = errno
                    if code == EINTR { continue }
                    throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO)
                }
                received += amount
            }
        }
        return result
    }

    private static func applyReceiveTimeout(socket: Int32, seconds: TimeInterval) throws {
        guard seconds.isFinite, seconds >= 0, seconds <= Double(Int32.max) else {
            throw POSIXError(.EINVAL)
        }
        let micros = Int64(ceil(seconds * 1_000_000))
        var tv = timeval(
            tv_sec: Int(micros / 1_000_000),
            tv_usec: Int32(micros % 1_000_000)
        )
        guard setsockopt(socket, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size)) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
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
