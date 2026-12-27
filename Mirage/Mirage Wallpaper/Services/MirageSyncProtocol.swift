//
//  Mirage Wallpaper
//
//  Copyright © 2026 王孝慈. All rights reserved.
//

import Foundation

// MARK: - Constants & Capabilities

/// Mirage Sync Protocol v2 (`MRGSYNC1`) wire constants, typed enumerations, data models,
/// and manifest validation. Depends only on `Foundation` so it is reusable in standalone tests.
enum MirageSyncProtocol {
    static let magicText = "MRGSYNC1"
    static let magicBytes = Data(magicText.utf8)
    static let version = 2
    static let serviceType = "_mirage-sync._tcp."
    static let defaultPort: UInt16 = 7895

    static let frameHeaderBytes = 8
    static let gcmTagBytes = 16
    static let maxHandshakeFrame = 16 * 1024
    static let defaultChunkSize = 256 * 1024
    static let maxChunkSize = 1024 * 1024
    static let maxEncryptedFrame = (1024 + 64) * 1024
    static let maxOfferFrame = 16 * 1024 * 1024
    static let maxOfferPlaintextBytes = maxOfferFrame - gcmTagBytes
    static let fileChunkPrefixBytes = 12

    static func maxEncryptedFrameSize(forRawType rawType: UInt8) -> Int {
        rawType == FrameType.transferOffer.rawValue ? maxOfferFrame : maxEncryptedFrame
    }

    static let maxFiles = 10_000
    static let maxPathUTF8Bytes = 1024
    static let maxProjectJSONBytes: UInt64 = 1024 * 1024
    static let maxTotalBytes: UInt64 = 32 * 1024 * 1024 * 1024

    enum FrameType: UInt8, Sendable {
        case clientHello = 0x01
        case serverHello = 0x02
        case clientAuth = 0x03
        case serverAuth = 0x04
        case clientPakeConfirm = 0x05
        case serverPakeConfirm = 0x06
        case ping = 0x10
        case pong = 0x11
        case transferOffer = 0x20
        case transferAccept = 0x21
        case fileHeader = 0x22
        case fileChunk = 0x23
        case transferCommit = 0x24
        case transferResult = 0x25
        case transferCancel = 0x26
        case error = 0x7F
    }

    enum Capability: String, Codable, CaseIterable, Sendable {
        case rawImage = "raw-image"
        case rawVideo = "raw-video"
        case rawScene = "raw-scene"
        case rawWeb = "raw-web"
        case resume
    }

    enum AuthMode: String, Codable, Sendable {
        case trusted
        case pin
        case qr
    }

    enum KeyExchangeMode: String, Codable, Sendable {
        case ecdhP256 = "ecdh-p256"
        case spake2P256 = "spake2-p256"
    }

    enum AuthStatus: String, Codable, Sendable {
        case ok
        case pinRequired = "pin_required"
        case failed = "auth_failed"
        case lockedOut = "locked_out"
        case versionMismatch = "version_mismatch"
    }

    enum ConflictPolicy: String, Codable, Sendable {
        case replace
        case keepBoth = "keep_both"
        case skipIfExists = "skip_if_exists"

        init(wireValue: String?) {
            self = wireValue.flatMap(Self.init(rawValue:)) ?? .replace
        }
    }

    enum SourceKind: String, Codable, Sendable {
        case workshop
        case local

        init(wireValue: String?) {
            self = wireValue.flatMap(Self.init(rawValue:)) ?? .local
        }
    }

    enum WallpaperType: String, Codable, Sendable {
        case image
        case video
        case scene
        case web

        var requiredCapability: Capability {
            switch self {
            case .image: return .rawImage
            case .video: return .rawVideo
            case .scene: return .rawScene
            case .web: return .rawWeb
            }
        }
    }

    enum ErrorCode: String, Codable, Sendable {
        case protocolError = "ERR_PROTOCOL"
        case authFailed = "ERR_AUTH_FAILED"
        case pinRequired = "ERR_PIN_REQUIRED"
        case lockedOut = "ERR_LOCKED_OUT"
        case versionMismatch = "ERR_VERSION_MISMATCH"
        case userDeclined = "ERR_USER_DECLINED"
        case insufficientSpace = "ERR_INSUFFICIENT_SPACE"
        case unsupportedType = "ERR_UNSUPPORTED_TYPE"
        case invalidManifest = "ERR_INVALID_MANIFEST"
        case busy = "ERR_BUSY"
        case checksumMismatch = "ERR_CHECKSUM_MISMATCH"
        case cancelled = "ERR_CANCELLED"
        case io = "ERR_IO"
    }

    static func validateOffer(_ offer: MirageSyncTransferOffer) throws {
        guard isValidTransferID(offer.transferID) else {
            throw MirageSyncError.invalidManifest("Invalid transferId")
        }
        guard isSupportedWallpaperType(offer.type) else {
            throw MirageSyncError.invalidManifest("Unsupported wallpaper type: \(offer.type)")
        }
        guard SourceKind(rawValue: offer.sourceKind) != nil else {
            throw MirageSyncError.invalidManifest("Invalid sourceKind: \(offer.sourceKind)")
        }
        guard !offer.files.isEmpty, offer.files.count <= maxFiles else {
            throw MirageSyncError.invalidManifest("Invalid file count: \(offer.files.count)")
        }
        var lowerPaths = Set<String>()
        lowerPaths.reserveCapacity(offer.files.count)
        var sum: UInt64 = 0
        var projectJSON: MirageSyncFileEntry?
        for (expectedIndex, entry) in offer.files.enumerated() {
            guard entry.index == expectedIndex else {
                throw MirageSyncError.invalidManifest("Non-sequential file index at \(expectedIndex)")
            }
            guard isSafeRelativePath(entry.path) else {
                throw MirageSyncError.invalidManifest("Unsafe relative path: \(entry.path)")
            }
            guard entry.size <= maxTotalBytes else {
                throw MirageSyncError.invalidManifest("File size out of bounds: \(entry.path)")
            }
            guard isLowercaseHexSHA256(entry.sha256) else {
                throw MirageSyncError.invalidManifest("Invalid SHA-256 for \(entry.path)")
            }
            let lower = entry.path.lowercased()
            guard lowerPaths.insert(lower).inserted else {
                throw MirageSyncError.invalidManifest("Case-insensitive duplicate path: \(entry.path)")
            }
            if lower == "project.json" {
                projectJSON = entry
            }
            guard maxTotalBytes - sum >= entry.size else {
                throw MirageSyncError.invalidManifest("Total wallpaper size exceeds protocol limit")
            }
            sum += entry.size
        }
        guard sum == offer.totalBytes else {
            throw MirageSyncError.invalidManifest("totalBytes mismatch")
        }
        for lower in lowerPaths {
            var searchStart = lower.startIndex
            while let slash = lower[searchStart...].firstIndex(of: "/") {
                let prefix = String(lower[..<slash])
                if lowerPaths.contains(prefix) {
                    throw MirageSyncError.invalidManifest("File/directory path collision: \(lower)")
                }
                searchStart = lower.index(after: slash)
            }
        }
        guard let project = projectJSON, project.size >= 1, project.size <= maxProjectJSONBytes else {
            throw MirageSyncError.invalidManifest("Missing or invalid project.json in offer")
        }
        _ = try encodeOffer(offer)
    }

    static func encodeOffer(_ offer: MirageSyncTransferOffer) throws -> Data {
        let data = try JSONSerialization.data(withJSONObject: offer.dictionaryRepresentation)
        guard data.count <= maxOfferPlaintextBytes else {
            throw MirageSyncError.invalidManifest(
                "Transfer offer exceeds maximum encoded frame size (\(data.count) > \(maxOfferPlaintextBytes) bytes)"
            )
        }
        return data
    }

    static func isSupportedWallpaperType(_ type: String) -> Bool {
        WallpaperType(rawValue: type) != nil
    }

    static func isValidTransferID(_ id: String) -> Bool {
        id.count == 36 && UUID(uuidString: id) != nil
    }

    static func canonicalTransferID(_ raw: String) -> String {
        guard let uuid = UUID(uuidString: raw) else {
            return raw.lowercased()
        }
        return uuid.uuidString.lowercased()
    }

    static func isValidDeviceID(_ id: String) -> Bool {
        guard !id.isEmpty, id.count <= 128 else { return false }
        for scalar in id.unicodeScalars {
            if scalar.value < 0x20 || scalar.value == 0x7F
                || CharacterSet.whitespacesAndNewlines.contains(scalar) {
                return false
            }
        }
        return true
    }

    static func isLowercaseHexSHA256(_ hex: String) -> Bool {
        guard hex.utf8.count == 64 else { return false }
        return hex.utf8.allSatisfy { byte in
            (UInt8(ascii: "0")...UInt8(ascii: "9")).contains(byte)
                || (UInt8(ascii: "a")...UInt8(ascii: "f")).contains(byte)
        }
    }

    static func isSafeRelativePath(_ path: String) -> Bool {
        guard !path.isEmpty,
              path.utf8.count <= maxPathUTF8Bytes,
              !path.contains("\0"),
              !path.contains("\\"),
              !path.hasPrefix("/"),
              !path.hasSuffix("/") else {
            return false
        }
        for scalar in path.unicodeScalars {
            if scalar.value < 0x20 || scalar.value == 0x7F {
                return false
            }
        }
        return path.split(separator: "/", omittingEmptySubsequences: false)
            .allSatisfy { !$0.isEmpty && $0 != "." && $0 != ".." }
    }

    static func sanitizeDisplay(_ raw: String?, maxCodePoints: Int = 64) -> String {
        guard let raw, !raw.isEmpty, maxCodePoints > 0 else { return "" }
        var out = ""
        var count = 0
        var lastSpace = false
        for scalar in raw.unicodeScalars {
            if count >= maxCodePoints { break }
            let value = scalar.value
            if value < 0x20 || value == 0x7F
                || (0x80...0x9F).contains(value)
                || (0x202A...0x202E).contains(value)
                || (0x2066...0x2069).contains(value)
                || value == 0x200E || value == 0x200F {
                continue
            }
            if CharacterSet.whitespacesAndNewlines.contains(scalar) {
                if !out.isEmpty && !lastSpace {
                    out.append(" ")
                    count += 1
                    lastSpace = true
                }
                continue
            }
            out.unicodeScalars.append(scalar)
            count += 1
            lastSpace = false
        }
        return out.trimmingCharacters(in: .whitespaces)
    }

    static func symbolName(forPlatform platform: String) -> String {
        switch platform.lowercased() {
        case "macos": return "laptopcomputer"
        case "linux", "windows": return "desktopcomputer"
        default: return "iphone"
        }
    }

    static func strictBool(_ value: Any?) -> Bool? {
        guard let number = value as? NSNumber,
              CFGetTypeID(number) == CFBooleanGetTypeID() else {
            return nil
        }
        return number.boolValue
    }

    static func nonNullString(_ value: Any?) -> String? {
        value as? String
    }

    static func int64Value(_ value: Any?) -> Int64? {
        guard let number = value as? NSNumber,
              CFGetTypeID(number) != CFBooleanGetTypeID() else {
            return nil
        }
        return number.int64Value
    }

    static func uint64Value(_ value: Any?) -> UInt64? {
        guard let signed = int64Value(value), signed >= 0 else { return nil }
        return UInt64(signed)
    }
}

// MARK: - Errors

enum MirageSyncError: LocalizedError, Sendable {
    case protocolError(String)
    case authRejected(status: String, message: String)
    case invalidManifest(String)
    case transferFailed(code: String, message: String)
    case cancelled
    case io(String)

    var errorCode: String {
        switch self {
        case .protocolError:
            return MirageSyncProtocol.ErrorCode.protocolError.rawValue
        case .authRejected(let status, _):
            switch MirageSyncProtocol.AuthStatus(rawValue: status) {
            case .pinRequired: return MirageSyncProtocol.ErrorCode.pinRequired.rawValue
            case .lockedOut: return MirageSyncProtocol.ErrorCode.lockedOut.rawValue
            case .versionMismatch: return MirageSyncProtocol.ErrorCode.versionMismatch.rawValue
            case .ok, .failed, nil: return MirageSyncProtocol.ErrorCode.authFailed.rawValue
            }
        case .invalidManifest:
            return MirageSyncProtocol.ErrorCode.invalidManifest.rawValue
        case .transferFailed(let code, _):
            return code
        case .cancelled:
            return MirageSyncProtocol.ErrorCode.cancelled.rawValue
        case .io:
            return MirageSyncProtocol.ErrorCode.io.rawValue
        }
    }

    var errorDescription: String? {
        switch self {
        case .protocolError(let message):
            return L("互传协议异常：%@", message)
        case .authRejected(let status, let message):
            switch MirageSyncProtocol.AuthStatus(rawValue: status) {
            case .pinRequired:
                return L("目标设备需要先开启配对并验证 PIN")
            case .lockedOut:
                return L("验证失败次数过多，已暂时锁定连接")
            case .versionMismatch:
                return L("互传协议版本不兼容，请升级两端客户端")
            case .ok, .failed, nil:
                return message.isEmpty ? L("配对或身份验证失败，请核对 PIN 后重试") : message
            }
        case .invalidManifest(let message):
            return message
        case .transferFailed(let code, let message):
            switch MirageSyncProtocol.ErrorCode(rawValue: code) {
            case .insufficientSpace:
                return L("目标设备存储空间不足")
            case .userDeclined:
                return L("对方拒绝了此次壁纸传输")
            case .unsupportedType:
                return message.isEmpty ? L("目标设备不支持直接运行此类型的原版壁纸。") : message
            case .busy:
                return L("该壁纸传输正在进行中，请稍后重试")
            case .checksumMismatch:
                return L("传输文件校验不匹配，请重试")
            default:
                return message.isEmpty ? L("传输失败（%@）", code) : message
            }
        case .cancelled:
            return L("互传已取消")
        case .io(let message):
            return message
        }
    }
}

// MARK: - Data Models

struct MirageSyncPeerInfo: Codable, Equatable, Sendable {
    let deviceID: String
    let deviceName: String
    let platform: String
    let appVersion: String
    let capabilities: [String]
    let fingerprintHex: String
    let maxOfferFrame: Int

    private enum CodingKeys: String, CodingKey {
        case deviceID = "deviceId"
        case deviceName
        case platform
        case appVersion
        case capabilities
        case fingerprintHex
        case maxOfferFrame
    }

    init(
        deviceID: String,
        deviceName: String,
        platform: String,
        appVersion: String,
        capabilities: [String],
        fingerprintHex: String,
        maxOfferFrame: Int = MirageSyncProtocol.maxEncryptedFrame
    ) {
        self.deviceID = deviceID
        let cleanName = MirageSyncProtocol.sanitizeDisplay(deviceName, maxCodePoints: 64)
        self.deviceName = cleanName.isEmpty ? "Mirage" : cleanName
        self.platform = MirageSyncProtocol.sanitizeDisplay(platform, maxCodePoints: 32).lowercased()
        self.appVersion = MirageSyncProtocol.sanitizeDisplay(appVersion, maxCodePoints: 32)
        self.capabilities = capabilities
        self.fingerprintHex = fingerprintHex.lowercased()
        self.maxOfferFrame = maxOfferFrame >= 4096
            ? min(maxOfferFrame, MirageSyncProtocol.maxOfferFrame)
            : MirageSyncProtocol.maxEncryptedFrame
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            deviceID: try container.decode(String.self, forKey: .deviceID),
            deviceName: try container.decodeIfPresent(String.self, forKey: .deviceName) ?? "Mirage",
            platform: try container.decodeIfPresent(String.self, forKey: .platform) ?? "",
            appVersion: try container.decodeIfPresent(String.self, forKey: .appVersion) ?? "",
            capabilities: try container.decodeIfPresent([String].self, forKey: .capabilities) ?? [],
            fingerprintHex: try container.decode(String.self, forKey: .fingerprintHex),
            maxOfferFrame: try container.decodeIfPresent(Int.self, forKey: .maxOfferFrame)
                ?? MirageSyncProtocol.maxEncryptedFrame
        )
    }

    var platformSymbolName: String {
        MirageSyncProtocol.symbolName(forPlatform: platform)
    }

    func hasCapability(_ capability: MirageSyncProtocol.Capability) -> Bool {
        capabilities.contains(capability.rawValue)
    }
}

struct MirageSyncFileEntry: Codable, Equatable, Sendable {
    let index: Int
    let path: String
    let size: UInt64
    let sha256: String

    var dictionaryRepresentation: [String: Any] {
        [
            "index": index,
            "path": path,
            "size": NSNumber(value: size),
            "sha256": sha256,
        ]
    }

    init(index: Int, path: String, size: UInt64, sha256: String) {
        self.index = index
        self.path = path
        self.size = size
        self.sha256 = sha256
    }

    init(dictionary: [String: Any]) throws {
        guard let index64 = MirageSyncProtocol.int64Value(dictionary["index"]),
              let index = Int(exactly: index64),
              let path = MirageSyncProtocol.nonNullString(dictionary["path"]),
              let size = MirageSyncProtocol.uint64Value(dictionary["size"]),
              let sha256 = MirageSyncProtocol.nonNullString(dictionary["sha256"]) else {
            throw MirageSyncError.protocolError("Malformed FileEntry")
        }
        self.init(index: index, path: path, size: size, sha256: sha256.lowercased())
    }
}

struct MirageSyncTransferOffer: Equatable, Sendable {
    let transferID: String
    let wallpaperID: String
    let sourceKind: String
    let title: String
    let type: String
    let contentRating: String
    let description: String
    let baked: Bool
    let dependencyID: String
    let totalBytes: UInt64
    let files: [MirageSyncFileEntry]

    var dictionaryRepresentation: [String: Any] {
        [
            "transferId": transferID,
            "wallpaperId": wallpaperID,
            "sourceKind": sourceKind,
            "title": title,
            "type": type,
            "contentRating": contentRating,
            "description": description,
            "baked": baked,
            "dependencyId": dependencyID,
            "totalBytes": NSNumber(value: totalBytes),
            "files": files.map(\.dictionaryRepresentation),
        ]
    }

    init(
        transferID: String,
        wallpaperID: String,
        sourceKind: String,
        title: String,
        type: String,
        contentRating: String,
        description: String,
        baked: Bool,
        dependencyID: String,
        totalBytes: UInt64,
        files: [MirageSyncFileEntry]
    ) {
        self.transferID = transferID
        self.wallpaperID = wallpaperID
        self.sourceKind = sourceKind
        self.title = title
        self.type = type
        self.contentRating = contentRating
        self.description = description
        self.baked = baked
        self.dependencyID = dependencyID
        self.totalBytes = totalBytes
        self.files = files
    }

    func withTransferID(_ transferID: String) -> MirageSyncTransferOffer {
        MirageSyncTransferOffer(
            transferID: transferID,
            wallpaperID: wallpaperID,
            sourceKind: sourceKind,
            title: title,
            type: type,
            contentRating: contentRating,
            description: description,
            baked: baked,
            dependencyID: dependencyID,
            totalBytes: totalBytes,
            files: files
        )
    }

    init(dictionary: [String: Any]) throws {
        guard let rawFiles = dictionary["files"] as? [[String: Any]],
              let totalBytes = MirageSyncProtocol.uint64Value(dictionary["totalBytes"]) else {
            throw MirageSyncError.protocolError("Malformed TransferOffer")
        }
        let entries = try rawFiles.map(MirageSyncFileEntry.init(dictionary:))
        self.init(
            transferID: MirageSyncProtocol.nonNullString(dictionary["transferId"]) ?? "",
            wallpaperID: MirageSyncProtocol.nonNullString(dictionary["wallpaperId"]) ?? "",
            sourceKind: MirageSyncProtocol.nonNullString(dictionary["sourceKind"])
                ?? MirageSyncProtocol.SourceKind.local.rawValue,
            title: MirageSyncProtocol.nonNullString(dictionary["title"]) ?? "",
            type: (MirageSyncProtocol.nonNullString(dictionary["type"]) ?? "").lowercased(),
            contentRating: MirageSyncProtocol.nonNullString(dictionary["contentRating"]) ?? "Unknown",
            description: MirageSyncProtocol.nonNullString(dictionary["description"]) ?? "",
            baked: MirageSyncProtocol.strictBool(dictionary["baked"]) ?? false,
            dependencyID: MirageSyncProtocol.nonNullString(dictionary["dependencyId"]) ?? "",
            totalBytes: totalBytes,
            files: entries
        )
    }
}

struct MirageSyncResumePlan: Equatable, Sendable {
    let index: Int
    let offset: UInt64
    let skip: Bool

    var dictionaryRepresentation: [String: Any] {
        [
            "index": index,
            "offset": NSNumber(value: offset),
            "skip": skip,
        ]
    }

    init(index: Int, offset: UInt64, skip: Bool) {
        self.index = index
        self.offset = offset
        self.skip = skip
    }

    init(dictionary: [String: Any]) throws {
        guard let index64 = MirageSyncProtocol.int64Value(dictionary["index"]),
              let index = Int(exactly: index64) else {
            throw MirageSyncError.protocolError("Malformed ResumePlan")
        }
        let offset = MirageSyncProtocol.uint64Value(dictionary["offset"]) ?? 0
        let skip = MirageSyncProtocol.strictBool(dictionary["skip"]) ?? false
        self.init(index: index, offset: offset, skip: skip)
    }
}

struct MirageSyncTransferAccept: Equatable, Sendable {
    let transferID: String
    let accepted: Bool
    let reason: String
    let conflictPolicy: MirageSyncProtocol.ConflictPolicy
    let resume: [MirageSyncResumePlan]

    var dictionaryRepresentation: [String: Any] {
        [
            "transferId": transferID,
            "accepted": accepted,
            "reason": reason,
            "conflictPolicy": conflictPolicy.rawValue,
            "resume": resume.map(\.dictionaryRepresentation),
        ]
    }

    init(
        transferID: String,
        accepted: Bool,
        reason: String,
        conflictPolicy: MirageSyncProtocol.ConflictPolicy,
        resume: [MirageSyncResumePlan]
    ) {
        self.transferID = transferID
        self.accepted = accepted
        self.reason = reason
        self.conflictPolicy = conflictPolicy
        self.resume = resume
    }

    init(dictionary: [String: Any]) throws {
        guard let accepted = MirageSyncProtocol.strictBool(dictionary["accepted"]) else {
            throw MirageSyncError.protocolError("Malformed TransferAccept")
        }
        let rawResume = dictionary["resume"] as? [[String: Any]] ?? []
        let resume = try rawResume.map(MirageSyncResumePlan.init(dictionary:))
        let policy = MirageSyncProtocol.ConflictPolicy(
            wireValue: MirageSyncProtocol.nonNullString(dictionary["conflictPolicy"])
        )
        self.init(
            transferID: MirageSyncProtocol.nonNullString(dictionary["transferId"]) ?? "",
            accepted: accepted,
            reason: MirageSyncProtocol.nonNullString(dictionary["reason"]) ?? "",
            conflictPolicy: policy,
            resume: resume
        )
    }
}

struct MirageSyncTransferResult: Equatable, Sendable {
    let transferID: String
    let ok: Bool
    let savedID: String
    let errorCode: String
    let message: String

    var dictionaryRepresentation: [String: Any] {
        [
            "transferId": transferID,
            "ok": ok,
            "savedId": savedID,
            "errorCode": errorCode,
            "message": message,
        ]
    }

    init(transferID: String, ok: Bool, savedID: String, errorCode: String, message: String) {
        self.transferID = transferID
        self.ok = ok
        self.savedID = savedID
        self.errorCode = errorCode
        self.message = message
    }

    init(dictionary: [String: Any]) throws {
        guard let ok = MirageSyncProtocol.strictBool(dictionary["ok"]) else {
            throw MirageSyncError.protocolError("Malformed TransferResult")
        }
        self.init(
            transferID: MirageSyncProtocol.nonNullString(dictionary["transferId"]) ?? "",
            ok: ok,
            savedID: MirageSyncProtocol.nonNullString(dictionary["savedId"]) ?? "",
            errorCode: MirageSyncProtocol.nonNullString(dictionary["errorCode"]) ?? "",
            message: MirageSyncProtocol.nonNullString(dictionary["message"]) ?? ""
        )
    }
}

// MARK: - QR Pairing URI

struct MirageSyncQRPairingPayload: Equatable, Sendable {
    let version: Int
    let host: String
    let port: UInt16
    let fingerprintHex: String
    let token: String
    let deviceID: String
    let deviceName: String

    private static let queryValueAllowed = CharacterSet(
        charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~"
    )

    var uriString: String {
        var pairs: [(String, String)] = [
            ("v", String(version)),
            ("h", host),
            ("p", String(port)),
            ("fp", fingerprintHex.lowercased()),
            ("t", token),
        ]
        if !deviceID.isEmpty {
            pairs.append(("id", deviceID))
        }
        let cleanName = MirageSyncProtocol.sanitizeDisplay(deviceName, maxCodePoints: 64)
        if !cleanName.isEmpty {
            pairs.append(("n", cleanName))
        }
        let query = pairs.map { key, value in
            let encoded = value.addingPercentEncoding(withAllowedCharacters: Self.queryValueAllowed) ?? value
            return "\(key)=\(encoded)"
        }.joined(separator: "&")
        return "miragesync://pair?\(query)"
    }

    init(
        version: Int,
        host: String,
        port: UInt16,
        fingerprintHex: String,
        token: String,
        deviceID: String,
        deviceName: String
    ) {
        self.version = version
        self.host = host
        self.port = port
        self.fingerprintHex = fingerprintHex
        self.token = token
        self.deviceID = deviceID
        self.deviceName = deviceName
    }

    init(uriString rawURI: String) throws {
        let trimmed = rawURI.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let components = URLComponents(string: trimmed),
              components.scheme?.lowercased() == "miragesync",
              components.host?.lowercased() == "pair" else {
            throw MirageSyncError.protocolError("Invalid QR pairing URI")
        }
        var params: [String: String] = [:]
        for item in components.queryItems ?? [] {
            params[item.name] = (item.value ?? "").replacingOccurrences(of: "+", with: " ")
        }
        guard let vStr = params["v"], let version = Int(vStr), version == MirageSyncProtocol.version else {
            throw MirageSyncError.protocolError("Unsupported QR pairing version")
        }
        guard let host = params["h"]?.trimmingCharacters(in: .whitespacesAndNewlines), !host.isEmpty,
              let pStr = params["p"], let portInt = Int(pStr), (1...65_535).contains(portInt),
              let port = UInt16(exactly: portInt) else {
            throw MirageSyncError.protocolError("Invalid host or port in QR pairing URI")
        }
        let fingerprint = (params["fp"] ?? "").lowercased()
        guard MirageSyncProtocol.isLowercaseHexSHA256(fingerprint) else {
            throw MirageSyncError.protocolError("Invalid fingerprint in QR pairing URI")
        }
        let token = params["t"] ?? ""
        guard (16...128).contains(token.count) else {
            throw MirageSyncError.protocolError("Invalid token in QR pairing URI")
        }
        let deviceID = params["id"] ?? ""
        if !deviceID.isEmpty && !MirageSyncProtocol.isValidDeviceID(deviceID) {
            throw MirageSyncError.protocolError("Invalid deviceId in QR pairing URI")
        }
        let deviceName = MirageSyncProtocol.sanitizeDisplay(params["n"], maxCodePoints: 64)
        self.init(
            version: version,
            host: host,
            port: port,
            fingerprintHex: fingerprint,
            token: token,
            deviceID: deviceID,
            deviceName: deviceName
        )
    }
}
